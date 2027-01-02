use super::*;

fn decode(raw: Option<String>) -> Result<Pack> {
    raw.map(|s| serde_json::from_str(&s).map_err(|_| StoryError::Storage))
        .unwrap_or_else(|| Ok(Pack::default()))
}

fn encode(pack: &Pack) -> Result<String> {
    serde_json::to_string(pack).map_err(|_| StoryError::Storage)
}

fn edits(db: &Connection, book: &str) -> Result<Option<String>> {
    Ok(db
        .query_row(
            "SELECT data FROM inventory_edits WHERE book=?1",
            [book],
            |r| r.get(0),
        )
        .optional()?)
}

// The previous scene's immutable snapshot plus any corrections made BEFORE
// the scene being regenerated. Later corrections belong to the discarded path.
fn read(db: &Connection, book: &str, through: u32, live: bool) -> Result<Pack> {
    if live {
        let next = db
            .query_row(
                "SELECT i.edits FROM turns t LEFT JOIN scene_inventory i ON t.scene=i.scene
             WHERE t.book=?1 AND t.ordinal=?2",
                params![book, i64::from(through) + 1],
                |r| r.get::<_, Option<String>>(0),
            )
            .optional()?;
        let overlay = match next {
            Some(data) => data,
            None => edits(db, book)?,
        };
        if overlay.is_some() {
            return decode(overlay);
        }
    }
    decode(
        db.query_row(
            "SELECT i.data FROM turns t JOIN scene_inventory i ON t.scene=i.scene
        WHERE t.book=?1 AND t.ordinal<=?2 ORDER BY t.ordinal DESC LIMIT 1",
            params![book, through],
            |r| r.get(0),
        )
        .optional()?,
    )
}

pub(crate) fn actual(db: &Connection, book: &str, through: u32) -> Result<Vec<Belonging>> {
    Ok(read(db, book, through, true)?.actual)
}

pub(crate) fn rewind(db: &Connection, book: &str, turn: u32) -> Result<()> {
    db.execute("DELETE FROM inventory_edits WHERE book=?1", [book])?;
    db.execute(
        "INSERT INTO inventory_edits
        SELECT ?1,i.edits FROM turns t JOIN scene_inventory i ON t.scene=i.scene
        WHERE t.book=?1 AND t.ordinal=?2 AND i.edits IS NOT NULL",
        params![book, turn],
    )?;
    Ok(())
}

pub(crate) fn context(
    db: &Connection,
    book: &str,
    through: u32,
    world: &World,
    narrator: bool,
) -> Result<String> {
    let pack = read(db, book, through, true)?;
    let items = if narrator { &pack.actual } else { &pack.known };
    let mut rows = Vec::new();
    for item in items.iter().filter(|item| narrator || item.qty > 0) {
        let Some(owner) = world
            .pages
            .iter()
            .find(|p| p.id == item.owner && p.category == PERSON)
        else {
            continue;
        };
        let mut row = serde_json::json!({"person":owner.title,"item":item});
        if narrator {
            let known = pack.known.iter().find(|v| v.id == item.id);
            if known != Some(item) {
                row["observed"] = serde_json::json!(known);
            }
        }
        rows.push(row);
    }
    if rows.is_empty() && pack.slots.is_empty() {
        return Ok(String::new());
    }
    let label = if narrator {
        "現在の持ち物（語り手専用。observedは主人公が最後に知った状態。省略なら現在と同じ、nullなら未公開。originは非公開の場合もある）"
    } else {
        "主人公が知る持ち物（他人は最後に見た時点。placeのある品は取りに戻るまで使えず、破損・装いも考慮）"
    };
    Ok(format!(
        "\n{label}\n{}",
        serde_json::json!({"slots":pack.slots,"items":rows})
    ))
}

pub(crate) fn save(
    db: &Connection,
    book: &str,
    scene: i64,
    world: &World,
    ops: Vec<Change>,
    public: [&str; 3],
    private: &mut Vec<String>,
) -> Result<Settlement> {
    if ops.len() > 16 {
        return Err(INVALID);
    }
    let overlay = edits(db, book)?;
    let mut pack = if overlay.is_some() {
        decode(overlay.clone())?
    } else {
        read(db, book, LAST, false)?
    };
    let before = pack.actual.clone();
    let mut charges = Vec::new();
    let mut memories: BTreeMap<String, Vec<String>> = BTreeMap::new();
    let changed = overlay.is_some() || !ops.is_empty();
    for op in ops {
        if let Action::Slots { labels } = &op.action
            && labels
                .iter()
                .any(|s| private.iter().any(|fact| s.contains(fact)))
        {
            return Err(INVALID);
        }
        if op.public && matches!(op.action, Action::Give { .. }) {
            let evidence = op.evidence.trim_end_matches(['？', '?', '。', '」', '』']);
            if [
                "渡そうか",
                "あげようか",
                "渡してもいい",
                "渡すつもり",
                "渡そうとした",
                "受け取らなかった",
            ]
            .iter()
            .any(|end| evidence.ends_with(end))
            {
                return Err(INVALID);
            }
        }
        if !matches!(op.action, Action::Slots { .. })
            && (!valid(&op.note, 80)
                || op.public && (!valid(&op.evidence, 160) || !public[0].contains(&op.evidence)))
        {
            return Err(INVALID);
        }
        let ids = pack.apply(
            world,
            op.action,
            &op.note,
            op.public,
            &op.evidence,
            &mut charges,
        )?;
        if op.public {
            for id in ids {
                memories.entry(id).or_default().push(op.note.clone());
            }
        }
    }
    for item in &pack.actual {
        // A tool's name may already be on a public wiki page, or a second
        // character may own the same kind of item. Ownership is the secret.
        if public.iter().any(|s| s.contains(&item.id)) {
            return Err(INVALID);
        }
        if !pack.known.iter().any(|x| x.id == item.id) {
            private.push(item.id.clone());
            if !pack.known.iter().any(|x| x.name == item.name) && !public[2].contains(&item.name) {
                if public[..2].iter().any(|s| s.contains(&item.name)) {
                    return Err(INVALID);
                }
                private.push(item.name.clone());
            }
        }
    }
    for (id, notes) in memories {
        let item = pack.known.iter().find(|x| x.id == id).ok_or(INVALID)?;
        let note = notes.join("\n");
        if private.iter().any(|fact| {
            [&note, &item.name, &item.slot, &item.place]
                .iter()
                .any(|s| s.contains(fact))
        }) {
            return Err(INVALID);
        }
        db.execute(
            "INSERT INTO item_memories(scene,item,note) VALUES(?1,?2,?3)",
            params![scene, id, note],
        )?;
    }
    if changed {
        // An NPC can consume a known item offstage. Retain the zero balance
        // only until the player learns of it via a later show operation.
        pack.actual
            .retain(|x| x.qty > 0 || pack.known.iter().any(|k| k.id == x.id && k.qty > 0));
        db.execute(
            "INSERT INTO scene_inventory(scene,data,edits) VALUES(?1,?2,?3)",
            params![scene, encode(&pack)?, overlay],
        )?;
        db.execute("DELETE FROM inventory_edits WHERE book=?1", [book])?;
    }
    Ok(Settlement {
        charges,
        before,
        after: pack.actual,
    })
}

#[uniffi::export]
impl StoryStore {
    pub fn inventory(&self, revision: String, through: Option<u32>) -> Result<Inventory> {
        self.current(&revision, |db, book| {
            let pack = read(db, book, through.unwrap_or(LAST), through.is_none())?;
            Ok(Inventory {
                items: pack.known,
                slots: pack.slots,
            })
        })
    }

    pub fn item_memories(
        &self,
        revision: String,
        id: String,
        through: u32,
    ) -> Result<Vec<ItemMemory>> {
        self.current(&revision, |db, book| {
            let mut q = db.prepare(
                "SELECT t.ordinal,m.note FROM turns t JOIN item_memories m ON m.scene=t.scene
                WHERE t.book=?1 AND m.item=?2 AND t.ordinal<=?3 ORDER BY t.ordinal DESC",
            )?;
            let rows = q.query_map(params![book, id, through], |r| {
                Ok(ItemMemory {
                    turn: r.get(0)?,
                    note: r.get(1)?,
                })
            })?;
            Ok(rows.collect::<rusqlite::Result<_>>()?)
        })
    }

    pub fn correct_item(&self, revision: String, item: Belonging) -> Result<StorySnapshot> {
        self.change(&revision, |db, state| {
            let book = state.world_id.as_deref().ok_or(StoryError::WrongStage)?;
            let world = state.world.as_ref().ok_or(StoryError::WrongStage)?;
            let mut pack = read(db, book, LAST, true)?;
            let old = pack.known.iter().find(|x| x.id == item.id).ok_or(INVALID)?;
            if old.name != item.name
                || old.origin != item.origin
                || old.tool != item.tool
                || person(world, &item.owner)? != item.owner
            {
                return Err(INVALID);
            }
            item.check(&pack.known)?;
            let index = pack.actual.iter().position(|x| x.id == item.id);
            if let Some(i) = index {
                if item.qty == 0 {
                    pack.actual.remove(i);
                } else {
                    pack.actual[i] = item.clone();
                }
            } else if item.qty > 0 {
                pack.actual.push(item.clone());
            }
            if pack.actual.iter().filter(|x| x.qty > 0).count() > 160 {
                return Err(INVALID);
            }
            // A correction concerns a known item. Don't expose another unseen
            // occupant via a slot conflict in the correction UI.
            if !item.slot.is_empty() {
                for other in &mut pack.actual {
                    if other.id != item.id && other.owner == item.owner && other.slot == item.slot {
                        other.slot.clear();
                    }
                }
            }
            pack.observe(item, &world.player)?;
            db.execute(
                "INSERT INTO inventory_edits(book,data) VALUES(?1,?2)
                ON CONFLICT(book) DO UPDATE SET data=excluded.data",
                params![book, encode(&pack)?],
            )?;
            Ok(())
        })
    }
}
