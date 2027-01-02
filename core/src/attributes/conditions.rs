//! A watch is bound to stable identities on the current scene path. The
//! narrator supplies scene observations, never the result of a comparison.
use super::{AttributeValue, Item, WORLD, attached, recurring, valid};
use crate::{Belonging, Result, StoryError, World};
use rusqlite::{Connection, OptionalExtension, params};
use serde::{Deserialize, Serialize};
use std::collections::HashSet;

const INVALID: StoryError = StoryError::TimelineMismatch;
pub(crate) const GUIDE: &str = r#"
将来の条件付きの出来事が決まったら【記録】のconditionsに登録。全て語り手専用。例は架空で、そのまま使わない。
"conditions":{"edits":[{"op":"watch","key":"gate_notice","all":[{"kind":"amount","page":"北門のid","item":"警戒度","cmp":"gte","value":80}],"event":"北門に手配書が貼られる","repeat":false}]}
keyは半角英数字と_のみ4〜40字。同じkeyで全置換、解除は{"op":"cancel","key":"gate_notice"}。登録時点以降に全条件が不成立→成立となった時に一度だけ。repeat:trueは外れて再成立するたび。成立済みを再登録しない。条件は1〜6個のAND。数値・財布のcmpはgte/gt/eq/lte/lt。状態なら{"kind":"state","page":"ページid","item":"月相","is":"満月"}。itemは同じページの項目idまたは項目名。世界全体はpage:"@world"。
対面・滞在は{"kind":"present","page":"人物や場所のid"}。持ち物は{"kind":"has","page":"持ち主の人物id","item":"品物id","equipped":true}。装備限定でなければfalse。新しい品は同一人物の一意な品名でも可。
訪問・合流・退出などで変化したらconditionsのpresentに、その時点で主人公がいる場所・直接会っている人物のページidの全一覧を入れる。誰もいなくなれば[]、省略は維持。地名の言及や回想だけでは変更しない。
発生判定は端末が行う。条件・key・未発生の結末は本文・要約・設定・候補・検索・ダイスに出さない。端末から発生指示が届いた場合だけ、その全件を今回の場面で描き、conditionsのfired配列に{"key":"該当key","evidence":"今回の本文から結果がわかる160字以内の引用"}を残す。条件を満たした変化は維持し、主人公の選択は委ねる。
"#;

#[derive(Default, Deserialize)]
#[serde(default, deny_unknown_fields)]
pub(crate) struct Patch {
    edits: Vec<Edit>,
    present: Option<Vec<String>>,
    fired: Vec<Receipt>,
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct Receipt {
    key: String,
    evidence: String,
}

#[derive(Deserialize)]
#[serde(tag = "op", rename_all = "snake_case", deny_unknown_fields)]
enum Edit {
    Watch(Watch),
    Cancel { key: String },
}

#[derive(Deserialize, Serialize)]
#[serde(deny_unknown_fields)]
struct Watch {
    key: String,
    all: Vec<Test>,
    event: String,
    #[serde(default)]
    repeat: bool,
}

#[derive(Deserialize, Serialize)]
#[serde(rename_all = "snake_case")]
enum Compare {
    Gte,
    Gt,
    Eq,
    Lte,
    Lt,
}

#[derive(Deserialize, Serialize)]
#[serde(tag = "kind", rename_all = "snake_case", deny_unknown_fields)]
enum Test {
    Amount {
        page: String,
        item: String,
        cmp: Compare,
        value: i64,
    },
    State {
        page: String,
        item: String,
        is: String,
    },
    Present {
        page: String,
    },
    Has {
        page: String,
        item: String,
        #[serde(default)]
        equipped: bool,
    },
}

struct Facts<'a> {
    items: &'a [Item],
    goods: &'a [Belonging],
    present: &'a [String],
}

impl Test {
    fn page(&self) -> &str {
        match self {
            Self::Amount { page, .. }
            | Self::State { page, .. }
            | Self::Present { page }
            | Self::Has { page, .. } => page,
        }
    }

    fn bind(&mut self, world: &World, facts: &Facts) -> Result<()> {
        if !attached(world, self.page()) {
            return Err(INVALID);
        }
        match self {
            Self::Amount { page, item, .. } | Self::State { page, item, .. } => {
                let mut candidates = facts
                    .items
                    .iter()
                    .filter(|a| a.page == *page && (a.id == *item || a.name == *item));
                let found = candidates.next().ok_or(INVALID)?;
                if candidates.next().is_some() {
                    return Err(INVALID);
                }
                *item = found.id.clone();
                match (self, &found.value) {
                    (
                        Self::Amount { .. },
                        AttributeValue::Number { .. } | AttributeValue::Money { .. },
                    ) => {}
                    (Self::State { is, .. }, AttributeValue::State { choices, .. })
                        if choices.contains(is) => {}
                    _ => return Err(INVALID),
                }
            }
            Self::Present { page } => {
                if page == WORLD {
                    return Err(INVALID);
                }
            }
            Self::Has { page, item, .. } => {
                let mut candidates = facts.goods.iter().filter(|b| {
                    b.owner == *page && b.qty > 0 && (b.id == *item || b.name == *item)
                });
                let found = candidates.next().ok_or(INVALID)?;
                if candidates.next().is_some() {
                    return Err(INVALID);
                }
                *item = found.id.clone();
            }
        }
        Ok(())
    }

    fn check(&self, facts: &Facts) -> bool {
        let lookup = |id: &str| {
            facts
                .items
                .iter()
                .find(|a| a.page == self.page() && a.id == id)
                .map(|a| &a.value)
        };
        match self {
            Self::Amount {
                item, cmp, value, ..
            } => {
                let Some(
                    AttributeValue::Number { amount, .. } | AttributeValue::Money { amount, .. },
                ) = lookup(item)
                else {
                    return false;
                };
                match cmp {
                    Compare::Gte => amount >= value,
                    Compare::Gt => amount > value,
                    Compare::Eq => amount == value,
                    Compare::Lte => amount <= value,
                    Compare::Lt => amount < value,
                }
            }
            Self::State { item, is, .. } => {
                matches!(lookup(item),Some(AttributeValue::State{label,..}) if label==is)
            }
            Self::Present { page } => facts.present.contains(page),
            Self::Has {
                page,
                item,
                equipped,
            } => facts.goods.iter().any(|b| {
                b.owner == *page
                    && b.id == *item
                    && b.qty > 0
                    && b.place.is_empty()
                    && (!equipped || !b.slot.is_empty())
            }),
        }
    }
}

#[derive(Serialize, Deserialize)]
struct Entry {
    watch: Watch,
    matched: bool,
    published: bool,
}

#[derive(Default, Serialize, Deserialize)]
struct State {
    present: Vec<String>,
    rules: Vec<Entry>,
}

fn read(db: &Connection, book: &str, through: u32) -> Result<State> {
    let raw: Option<String> = db
        .query_row(
            "SELECT c.data FROM turns t JOIN scene_conditions c ON t.scene=c.scene
        WHERE t.book=?1 AND t.ordinal<=?2 ORDER BY t.ordinal DESC LIMIT 1",
            params![book, through],
            |r| r.get(0),
        )
        .optional()?;
    raw.map(|s| serde_json::from_str(&s).map_err(|_| StoryError::Storage))
        .unwrap_or_else(|| Ok(State::default()))
}

pub(super) fn context(db: &Connection, book: &str, through: u32, world: &World) -> Result<String> {
    let engine = Engine::load(db, book, through, world)?;
    let state = engine.state;
    if state.rules.is_empty() && state.present.is_empty() {
        return Ok(String::new());
    }
    // Keep outcomes out of ordinary requests, including lookups. They are
    // supplied only by an authorized correction for a real rising edge.
    let rules: Vec<_> = state
        .rules
        .iter()
        .map(|r| {
            serde_json::json!({
                "key":r.watch.key, "all":r.watch.all,
                "repeat":r.watch.repeat, "matched":r.matched
            })
        })
        .collect();
    Ok(format!(
        "\n条件付きの出来事（語り手専用。登録済み）\n{}",
        serde_json::json!({"present":state.present,"watches":rules})
    ))
}

#[derive(Default)]
pub(super) struct Engine {
    state: State,
    dirty: bool,
    due: Vec<usize>,
    pub goods: Vec<Belonging>,
    pub scheduled: Option<String>,
    pub needs_correction: bool,
}

impl Engine {
    pub fn load(db: &Connection, book: &str, through: u32, world: &World) -> Result<Self> {
        let mut state = read(db, book, through)?;
        let size = (state.rules.len(), state.present.len());
        state
            .rules
            .retain(|r| r.watch.all.iter().all(|t| attached(world, t.page())));
        state.present.retain(|p| attached(world, p));
        Ok(Self {
            dirty: size != (state.rules.len(), state.present.len()),
            state,
            ..Default::default()
        })
    }

    // Sample at each scheduled instant and once after ordinary scene changes.
    // A watch can be due at most once within a single scene.
    pub fn sample(&mut self, items: &[Item]) -> bool {
        let facts = Facts {
            items,
            goods: &self.goods,
            present: &self.state.present,
        };
        for (i, entry) in self.state.rules.iter_mut().enumerate() {
            let matched = entry.watch.all.iter().all(|t| t.check(&facts));
            if matched != entry.matched {
                self.dirty = true;
                entry.matched = matched;
                if matched && !self.due.contains(&i) {
                    self.due.push(i);
                }
            }
        }
        !self.due.is_empty()
    }

    fn keys(&self) -> Vec<String> {
        self.due
            .iter()
            .map(|i| self.state.rules[*i].watch.key.clone())
            .collect()
    }

    pub fn instruct(&self, draft: &mut recurring::Draft, at: &str, report: String) {
        let events: Vec<_> = self
            .due
            .iter()
            .map(|i| {
                let watch = &self.state.rules[*i].watch;
                serde_json::json!({"key":watch.key,"event":watch.event})
            })
            .collect();
        draft.expected = self.keys();
        draft.corrected_at = Some(at.to_owned());
        draft.correction = Some(format!(
            "端末で確定した場面（語り手専用資料）\n{report}\n発生指示（conditions.firedで全件を記録）\n{}",
            serde_json::json!(events)
        ));
    }

    pub fn resolve(
        &mut self,
        items: &[Item],
        patch: &Patch,
        world: &World,
        reply: &str,
        session: &recurring::Session,
    ) -> Result<()> {
        if let Some(present) = &patch.present {
            if present.len() > 32 || present.iter().any(|id| id == WORLD || !attached(world, id)) {
                return Err(INVALID);
            }
            self.state.present.clone_from(present);
            self.dirty = true;
        }
        self.sample(items);
        let mut draft = session.lock().map_err(|_| StoryError::Storage)?;
        if (!self.due.is_empty() || self.needs_correction) && draft.correction.is_none() {
            let at = &world.timeline.at;
            let report = self.scheduled.take().unwrap_or_else(|| {
                serde_json::json!({"at":at,"pause":false,"present":self.state.present}).to_string()
            });
            self.instruct(&mut draft, at, report);
            draft.keep_changes = true;
            return Err(INVALID);
        }
        if draft.expected != self.keys()
            || patch.fired.len() != self.due.len()
            || draft.expected.iter().any(|key| {
                !patch.fired.iter().any(|f| {
                    &f.key == key && valid(&f.evidence, 160) && reply.contains(&f.evidence)
                })
            })
        {
            return Err(INVALID);
        }
        Ok(())
    }

    pub fn save(
        mut self,
        db: &Connection,
        scene: i64,
        items: &[Item],
        world: &World,
        patch: Patch,
        public: [&str; 3],
    ) -> Result<Vec<String>> {
        if patch.edits.len() > 8 {
            return Err(INVALID);
        }
        let mut seen = HashSet::new();
        let mut hidden = vec![];
        for (i, s) in self.state.rules.iter_mut().enumerate() {
            if self.due.contains(&i) {
                s.published = true;
                seen.insert(s.watch.key.clone());
            } else if !s.published {
                hidden.push(s.watch.event.clone());
            }
        }
        self.state
            .rules
            .retain(|r| r.watch.repeat || !seen.contains(&r.watch.key));
        let facts = Facts {
            items,
            goods: &self.goods,
            present: &self.state.present,
        };
        for op in patch.edits {
            self.dirty = true;
            let key = match &op {
                Edit::Watch(w) => &w.key,
                Edit::Cancel { key } => key,
            };
            if !seen.insert(key.clone()) {
                return Err(INVALID);
            }
            let pos = self.state.rules.iter().position(|r| r.watch.key == *key);
            match op {
                Edit::Cancel { .. } => {
                    self.state.rules.remove(pos.ok_or(INVALID)?);
                }
                Edit::Watch(mut watch) => {
                    if !(4..=40).contains(&watch.key.len())
                        || !watch
                            .key
                            .bytes()
                            .all(|b| b.is_ascii_alphanumeric() || b == b'_')
                        || !valid(&watch.event, 160)
                        || !(1..=6).contains(&watch.all.len())
                    {
                        return Err(INVALID);
                    }
                    for t in &mut watch.all {
                        t.bind(world, &facts)?;
                    }
                    let matched = watch.all.iter().all(|t| t.check(&facts));
                    hidden.push(watch.event.clone());
                    let entry = Entry {
                        watch,
                        matched,
                        published: false,
                    };
                    if let Some(i) = pos {
                        self.state.rules[i] = entry;
                    } else {
                        self.state.rules.push(entry);
                    }
                }
            }
        }
        // Keys are private, including on the turn a watch fires or is removed.
        // Check prose separately from the serialized world's field names.
        let keys = seen
            .iter()
            .chain(self.state.rules.iter().map(|r| &r.watch.key));
        for key in keys {
            if public[..2].iter().any(|text| text.contains(key))
                || world.pages.iter().any(|p| {
                    p.title.contains(key) || p.sections.iter().any(|s| s.body.contains(key))
                })
            {
                return Err(INVALID);
            }
        }
        if self.state.rules.len() > 32
            || hidden.iter().any(|s| public.iter().any(|p| p.contains(s)))
        {
            return Err(INVALID);
        }
        if self.dirty {
            let data = serde_json::to_string(&self.state).map_err(|_| StoryError::Storage)?;
            db.execute(
                "INSERT INTO scene_conditions(scene,data) VALUES(?1,?2)",
                params![scene, data],
            )?;
        }
        Ok(hidden)
    }
}
