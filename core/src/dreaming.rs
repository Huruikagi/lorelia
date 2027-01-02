//! Private planning between scenes. A plan uses the current path but cannot
//! advance the main revision, replace a pending turn or mutate a shared scene.
use crate::{
    Generation, Result, SceneRecord, StoryError, StoryStore, World, people::SceneNotes,
    record::Entry, secrets::Fact,
};
use rusqlite::{Connection, OptionalExtension, params};
use serde::{Deserialize, Serialize};
use serde_json::json;
use std::{collections::HashSet, sync::Arc};

mod plan;
pub use plan::{DreamMode, DreamPlan};
#[cfg(test)]
mod tests;

pub(crate) const GUIDE: &str = r#"
本編で旅立ち・事件の決着・就寝など自然な節目に達した時だけ【記録】に "breakpoint":true を加えます。
語り手専用の構想がある時、方針や案は未確定。プレイヤーの意思と既出の事実を優先し、合わない案は見送る。予定や公開設定に転記せず、本文・要約・確認・設定に案や方針の文面や存在を出さない。今回の本文で実際に伏線を描いた、展開した、または回収した案のみ "dreams":[{"id":1,"stage":"hint","evidence":"本文から該当箇所を160字以内で引用"}] を記録。stageはhint、active、resolved。参照しただけで進めない。確定済みの非公開事実は通常のrevealsで開示する。
"#;
const BAD: StoryError = StoryError::InvalidRecord;
fn valid(text: &str, max: usize) -> bool {
    crate::people::valid(text, max) && !text.chars().any(char::is_control) && !text.contains('【')
}

#[derive(Clone, Copy, Debug, PartialEq, Eq, PartialOrd, Ord, Serialize, Deserialize, Default)]
#[serde(rename_all = "snake_case")]
enum Stage {
    #[default]
    Held,
    Hint,
    Active,
    Resolved,
    Discarded,
}

#[derive(Debug, Deserialize)]
#[serde(deny_unknown_fields)]
pub(crate) struct Progress {
    id: u32,
    stage: Stage,
    evidence: String,
}

#[derive(Clone, Debug, Serialize, Deserialize)]
struct Note {
    id: u32,
    idea: String,
    tags: Vec<String>,
    cues: Vec<String>,
    created: u32,
    last_read: Option<u32>,
    stage: Stage,
}

impl Note {
    fn open(&self) -> bool {
        self.stage < Stage::Resolved
    }
    fn age(&self, turn: u32) -> u32 {
        turn.saturating_sub(self.last_read.unwrap_or(self.created))
    }
    fn relevance(&self, focus: &str) -> u32 {
        // Short situational cues work even when no character name is present.
        let topic = self.tags.iter().any(|t| focus.contains(t));
        let opportunity = self.cues.iter().any(|cue| focus.contains(cue));
        u32::from(topic) * 4
            + u32::from(opportunity) * 5
            + u32::from(self.stage == Stage::Hint) * 2
            + u32::from(self.stage == Stage::Active)
    }
}

#[derive(Default, Clone, Debug, Serialize, Deserialize)]
struct State {
    last: Option<u32>,
    breakpoint: bool,
    serial: u32,
    focus: Vec<String>,
    notes: Vec<Note>,
    staged: Vec<Fact>,
    additions: Vec<Entry>,
}

fn decode(raw: Option<String>) -> Result<State> {
    raw.map(|s| serde_json::from_str(&s).map_err(|_| StoryError::Storage))
        .unwrap_or_else(|| Ok(State::default()))
}
fn live(db: &Connection, book: &str) -> Result<State> {
    decode(
        db.query_row("SELECT data FROM dreams WHERE book=?1", [book], |r| {
            r.get(0)
        })
        .optional()?,
    )
}
fn encode(state: &State) -> Result<String> {
    serde_json::to_string(state).map_err(|_| StoryError::Storage)
}
fn write(db: &Connection, book: &str, state: &State) -> Result<()> {
    db.execute(
        "INSERT OR REPLACE INTO dreams(book,data) VALUES(?1,?2)",
        params![book, encode(state)?],
    )?;
    Ok(())
}

pub(crate) fn discard_additions(db: &Connection, book: &str) -> Result<()> {
    let mut state = live(db, book)?;
    if !state.additions.is_empty() {
        state.additions.clear();
        write(db, book, &state)?;
    }
    Ok(())
}

#[derive(Default, Debug)]
pub(crate) struct Selection {
    state: State,
    selected: Vec<u32>,
}

fn pick(state: &State, turn: u32, focus: &str) -> Vec<u32> {
    let mut ranked: Vec<_> = state
        .notes
        .iter()
        .filter(|n| n.open() && n.relevance(focus) > 0)
        .collect();
    ranked.sort_by_key(|n| std::cmp::Reverse((n.relevance(focus), n.age(turn))));
    let mut ids: Vec<_> = ranked.iter().take(3).map(|n| n.id).collect();
    // Occasionally revisit an old thread, even without a lexical match.
    if turn.is_multiple_of(4) {
        let old: Vec<_> = state
            .notes
            .iter()
            .filter(|n| n.open() && n.age(turn) >= 8 && !ids.contains(&n.id))
            .collect();
        if !old.is_empty() {
            ids.truncate(2);
            ids.push(old[getrandom::u32().unwrap_or(0) as usize % old.len()].id);
        }
    }
    ids
}

pub(crate) fn select(
    db: &Connection,
    book: &str,
    through: u32,
    focus: &str,
    context: &mut String,
) -> Result<Selection> {
    // For a rewrite, the frozen input of the scene being replaced is authoritative.
    let prior = db
        .query_row(
            "SELECT d.prior FROM turns t LEFT JOIN scene_dreams d ON d.scene=t.scene
        WHERE t.book=?1 AND t.ordinal=?2",
            params![book, i64::from(through) + 1],
            |r| r.get::<_, Option<String>>(0),
        )
        .optional()?;
    let state = match prior {
        Some(raw) => decode(raw)?,
        None => live(db, book)?,
    };
    let selected = pick(&state, through, focus);
    if !state.focus.is_empty() || !selected.is_empty() || !state.staged.is_empty() {
        let notes: Vec<_> = state
            .notes
            .iter()
            .filter(|n| selected.contains(&n.id))
            .collect();
        context.push_str(&format!(
            "\n語り手専用・当面の方針と構想（未確定。stagedのみ確定済みの非公開事実）\n{}",
            json!({"focus":state.focus,"ideas":notes,"staged":state.staged})
        ));
    }
    Ok(Selection { state, selected })
}

impl Selection {
    pub(crate) fn discard_additions(&mut self) {
        self.state.additions.clear();
    }

    pub(crate) fn apply_additions(&self, frame: &mut SceneRecord) {
        // A suggestion never replaces an existing section. Skip a conflicting
        // title or page change, even if that change came from this turn.
        for entry in &self.state.additions {
            let before = frame.before.pages.iter().find(|p| p.id == entry.id);
            let after = frame.after.pages.iter().find(|p| p.id == entry.id);
            if before != after
                || (entry.id.is_empty() && frame.after.pages.iter().any(|p| p.title == entry.page))
            {
                continue;
            }
            if let Some(new) = append(&frame.after, entry) {
                frame.after = new;
            }
        }
    }

    pub(crate) fn commit(
        &self,
        db: &Connection,
        book: &str,
        scene: i64,
        turn: u32,
        notes: &mut SceneNotes,
        public: [&str; 3],
    ) -> Result<()> {
        let mut state = self.state.clone();
        if state.last.is_none() && !state.breakpoint && !notes.breakpoint {
            db.execute("DELETE FROM dreams WHERE book=?1", [book])?;
            return Ok(());
        }
        state.breakpoint = notes.breakpoint;
        state.additions.clear();
        notes.secrets.staged = std::mem::take(&mut state.staged);
        // Outcomes of earlier turns remain in their immutable scene snapshots.
        state.notes.retain(Note::open);
        for n in &mut state.notes {
            if !self.selected.contains(&n.id) {
                continue;
            }
            notes.private_dreams.push(n.idea.clone());
            n.last_read = Some(turn);
            if let Some(progress) = notes.dreams.iter().find(|p| {
                p.id == n.id
                    && p.stage > n.stage
                    && p.stage <= Stage::Resolved
                    && valid(&p.evidence, 160)
                    && public[0].contains(&p.evidence)
            }) {
                n.stage = progress.stage;
            }
        }
        notes.private_dreams.extend(state.focus.iter().cloned());
        // A previous manual edit must not make every subsequent turn fail.
        // Compare only newly exposed text when an exact match is found.
        if notes
            .private_dreams
            .iter()
            .any(|s| public[0].contains(s) || public[1].contains(s))
        {
            return Err(BAD);
        }
        if notes.private_dreams.iter().any(|s| public[2].contains(s)) {
            let original: String =
                db.query_row("SELECT world FROM books WHERE id=?1", [book], |row| {
                    row.get(0)
                })?;
            if notes
                .private_dreams
                .iter()
                .any(|s| public[2].contains(s) && !original.contains(s))
            {
                return Err(BAD);
            }
        }
        db.execute(
            "INSERT INTO scene_dreams(scene,prior,data) VALUES(?1,?2,?3)",
            params![scene, encode(&self.state)?, encode(&state)?],
        )?;
        write(db, book, &state)
    }
}

fn append(world: &World, entry: &Entry) -> Option<World> {
    let mut next = world.clone();
    if entry.id.is_empty() {
        if world
            .pages
            .iter()
            .any(|p| p.title.trim() == entry.page.trim())
        {
            return None;
        }
    } else {
        let p = world
            .pages
            .iter()
            .find(|p| p.id == entry.id && p.title == entry.page && p.category == entry.category)?;
        if p.sections
            .iter()
            .any(|s| s.body.contains(entry.body.trim()))
        {
            return None;
        }
    }
    crate::record::update_section(
        &mut next,
        entry.clone(),
        &mut HashSet::new(),
        &HashSet::new(),
    )
    .ok()?;
    next.bind_links();
    next.validate().ok()?;
    Some(next)
}
