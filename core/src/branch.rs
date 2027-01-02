//! Fork the active path in one transaction. Each world owns its scenes, so
//! existing deletion, rewrite, checkpoint and interlude semantics stay local.
use crate::{Result, SceneRecord, StoryError, StorySnapshot, StoryStore, World};
use rusqlite::{Connection, params};
use std::collections::HashSet;

#[uniffi::export]
impl StoryStore {
    pub fn branch_book(
        &self,
        revision: String,
        through: u32,
        name: String,
    ) -> Result<StorySnapshot> {
        let name = name.trim();
        if name.chars().count() > 40 || name.chars().any(char::is_control) {
            return Err(StoryError::InvalidRecord);
        }
        self.change(&revision, |db, state| {
            let source = state.world_id.as_deref().ok_or(StoryError::WrongStage)?;
            if state.opening.is_none() || through > state.turn_count {
                return Err(StoryError::WrongStage);
            }
            let (initial, payload): (String, Vec<u8>) = db.query_row(
                "SELECT b.initial,f.payload FROM books b JOIN turns t ON b.id=t.book
                 JOIN frames f ON f.scene=t.scene WHERE b.id=?1 AND t.ordinal=?2",
                params![source, through],
                |r| Ok((r.get(0)?, r.get(1)?)),
            )?;
            // Even the latest autosave can contain edits made after this reply.
            let world = SceneRecord::decode(&payload)?.after;
            let target = uuid::Uuid::new_v4().to_string();
            db.execute(
                "INSERT INTO books(id,initial,world) VALUES(?1,?2,?3)",
                params![target, initial, world.encode()?],
            )?;
            db.execute(
                "INSERT INTO branches(book,ordinal,name) VALUES(?1,?2,?3)",
                params![target, through, name],
            )?;
            copy_path(db, source, &target, through)?;
            db.execute("INSERT INTO dreams SELECT ?1,d.data FROM turns t JOIN scene_dreams d ON d.scene=t.scene
                WHERE t.book=?1 AND t.ordinal=?2",params![target,through])?;
            copy_photos(db, source, &target, World::decode(initial)?, &world)?;
            db.execute(
                "INSERT INTO journals(book,data)
                 SELECT ?1,j.data FROM turns t JOIN scene_journals j ON j.scene=t.scene
                 WHERE t.book=?1 ORDER BY t.ordinal DESC LIMIT 1",
                [&target],
            )?;
            db.execute("UPDATE library SET active=?1", [&target])?;
            Ok(())
        })
    }
}

fn copy_path(db: &Connection, source: &str, target: &str, through: u32) -> Result<()> {
    // The immediate write transaction reserves a contiguous range for this
    // path. Source IDs may have gaps, e.g. after a rewrite or checkpoint load.
    let base: i64 = db.query_row("SELECT coalesce(max(id),0) FROM scenes", [], |r| r.get(0))?;
    let base = base.checked_add(1).ok_or(StoryError::Storage)?;
    base.checked_add(i64::from(through))
        .ok_or(StoryError::Storage)?;
    let expected = through as usize + 1;
    let copied = db.execute(
        "INSERT INTO scenes(id,book,prompt,reply,recap)
         SELECT ?1+t.ordinal,?2,s.prompt,s.reply,s.recap FROM turns t JOIN scenes s ON s.id=t.scene
         WHERE t.book=?3 AND s.book=?3 AND t.ordinal<=?4",
        params![base, target, source, through],
    )?;
    if copied != expected {
        return Err(StoryError::Storage);
    }
    db.execute(
        "INSERT INTO turns(book,ordinal,scene)
         SELECT ?1,ordinal,?2+ordinal FROM turns WHERE book=?3 AND ordinal<=?4",
        params![target, base, source, through],
    )?;
    // Copy only metadata reached by this prefix. In particular private facts,
    // disclosures, scheduled events and people's beliefs are all path-local.
    for (table, columns) in [
        ("frames", "payload"),
        ("scene_times", "at"),
        ("agendas", "data"),
        ("secrets", "topic,fact,tags"),
        ("knowledge", "person,topic,kind,belief,source,place,at"),
        ("milestones", "player,person,at,summary,relation"),
        ("interludes", "person,name,since,at,report,body"),
        ("scene_journals", "data"),
        ("scene_attributes", "data"),
        ("scene_recurring", "data"),
        ("scene_conditions", "data"),
        ("scene_dreams", "prior,data"),
        ("wallet_entries", "wallet,seq,note,delta,balance,opening"),
        ("scene_inventory", "data,edits"),
        ("item_memories", "item,note"),
        ("draw_tables", "name,data"),
    ] {
        let count = db.execute(
            &format!(
                "INSERT INTO {table}(scene,{columns})
             SELECT ?1+t.ordinal,{columns} FROM turns t JOIN {table} item ON item.scene=t.scene
             WHERE t.book=?2 AND t.ordinal<=?3"
            ),
            params![base, source, through],
        )?;
        if table == "frames" && count != expected {
            return Err(StoryError::Storage);
        }
    }
    Ok(())
}

fn collect_photos(keys: &mut HashSet<String>, world: &World) {
    keys.extend(world.pages.iter().filter_map(|p| p.photo.clone()));
}

fn copy_photos(
    db: &Connection,
    source: &str,
    target: &str,
    initial: World,
    current: &World,
) -> Result<()> {
    // Old portraits remain viewable in the archive, but a later replacement
    // (or one on a discarded path) must not follow the player into this world.
    let total = db.query_row(
        "SELECT count(*) FROM portraits WHERE book=?1",
        [source],
        |r| r.get::<_, u32>(0),
    )? as usize;
    let mut keys = HashSet::new();
    collect_photos(&mut keys, &initial);
    collect_photos(&mut keys, current);
    if keys.len() < total {
        let mut q = db.prepare(
            "SELECT payload FROM turns t JOIN frames f ON f.scene=t.scene WHERE t.book=?1",
        )?;
        let mut rows = q.query([target])?;
        while let Some(row) = rows.next()? {
            let record = SceneRecord::decode(&row.get::<_, Vec<u8>>(0)?)?;
            collect_photos(&mut keys, &record.before);
            collect_photos(&mut keys, &record.after);
            if keys.len() == total {
                break;
            }
        }
    }
    let mut insert = db.prepare(
        "INSERT INTO portraits(book,id,png) SELECT ?1,id,png FROM portraits WHERE book=?2 AND id=?3"
    )?;
    for key in keys {
        if insert.execute(params![target, source, key])? != 1 {
            return Err(StoryError::Storage);
        }
    }
    Ok(())
}
