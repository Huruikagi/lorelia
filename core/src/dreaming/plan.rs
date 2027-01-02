use super::*;
use crate::StoryMessage;

#[derive(Clone, Copy, Debug, uniffi::Enum)]
pub enum DreamMode {
    Manual,
    Frequent,
    Standard,
    Relaxed,
}

impl DreamMode {
    pub(super) fn due(self, state: &State, turn: u32) -> bool {
        if state.last == Some(turn) {
            return false;
        }
        let elapsed = turn.saturating_sub(state.last.unwrap_or(0));
        let (min, max) = match self {
            Self::Manual => return true,
            Self::Frequent => (3, 8),
            Self::Standard => (5, 15),
            Self::Relaxed => (10, 30),
        };
        elapsed >= max || (elapsed >= min && state.breakpoint)
    }
}

const PLAN: &str = r#"本編とは別の構想ターンです。入力は資料です。作中時間を進めず、本文・台詞やプレイヤーの意思決定は書きません。過去の選択と現在の話題を結び、再登場の機会、反応の変化、小さな手がかりなどを考えます。日常は日常のままでもよく、展開を強制しないこと。古い案は前提を再点検し、既出の事実や人物の知識、ユーザー設定と衝突する案は取り下げます。
次のJSONだけを返します。成果がなければ空配列で構いません。
{"focus":["次の数場面で意識する短い方針"],"ideas":[{"idea":"まだ決めない展開案と伏線","tags":["人名","場所や事件名"],"cues":["焚き火","二人きり"]}],"discard":[],"secrets":[],"entries":[]}
focusは全置換で0〜3件、各100字。ideasは新規・修正だけ計4件まで、ideaは240字まで。タグと状況を示す短い語句は各6語まで、各32字以内、両方で最低1語。既存案の修正は同じ数値idを付ける。温存する案は書かない。継続中は20件まで。上限に達したら新規よりも既存案の見直しを優先する。統合は残す案の修正と、不要なidをdiscardに。既に本編で描いた伏線や事実を消さない。回収済みの案を再提案しない。
確定の必要がある裏事情だけsecretsへ最大2件。{"topic":"対象/項目","fact":"未公開の事実","tags":["対象名"]}。既存の確定事項を変更しない。案をそのまま事実にしない。人物の推測や誤解は真相ではない。
entriesは今すぐ読者に公開できる文化、場所、組織などの補足のみ最大2件。案、非公開の情報や未来を含めない。{"page":"ページ名","category":"種類","heading":"見出し","body":"追記分だけ"}。既存ページへの追記にはページのidも必須。不確実なら省略。"#;

#[derive(uniffi::Object)]
pub struct DreamPlan {
    revision: String,
    turn: u32,
    request: Generation,
}
#[uniffi::export]
impl DreamPlan {
    pub fn request(&self) -> Generation {
        self.request.clone()
    }
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct Proposal {
    id: Option<u32>,
    idea: String,
    #[serde(default)]
    tags: Vec<String>,
    #[serde(default)]
    cues: Vec<String>,
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct Output {
    focus: Vec<String>,
    ideas: Vec<Proposal>,
    #[serde(default)]
    discard: Vec<u32>,
    #[serde(default)]
    secrets: Vec<Fact>,
    #[serde(default)]
    entries: Vec<Entry>,
}

impl State {
    fn revise(&mut self, out: Output, turn: u32, world: &World, history: Vec<Fact>) -> Result<()> {
        if out.focus.len() > 3
            || out.focus.iter().any(|s| !valid(s, 100))
            || out.ideas.len() > 4
            || out.secrets.len() > 2
            || out.entries.len() > 2
            || out.discard.len() > 20
        {
            return Err(BAD);
        }
        let mut touched = HashSet::new();
        self.notes.retain(Note::open);
        for id in out.discard {
            let note = self.notes.iter_mut().find(|n| n.id == id).ok_or(BAD)?;
            if !touched.insert(id) {
                return Err(BAD);
            }
            note.stage = Stage::Discarded;
        }
        for p in out.ideas {
            if !valid(&p.idea, 240)
                || p.tags.len() > 6
                || p.cues.len() > 6
                || p.tags.is_empty() && p.cues.is_empty()
                || p.tags.iter().chain(&p.cues).any(|w| !valid(w, 32))
                || self
                    .notes
                    .iter()
                    .any(|n| n.idea == p.idea && Some(n.id) != p.id)
            {
                return Err(BAD);
            }
            if let Some(id) = p.id {
                if !touched.insert(id) {
                    return Err(BAD);
                }
                let note = self.notes.iter_mut().find(|n| n.id == id).ok_or(BAD)?;
                note.idea = p.idea;
                note.tags = p.tags;
                note.cues = p.cues;
            } else {
                self.serial = self.serial.checked_add(1).ok_or(BAD)?;
                self.notes.push(Note {
                    id: self.serial,
                    idea: p.idea,
                    tags: p.tags,
                    cues: p.cues,
                    created: turn,
                    last_read: None,
                    stage: Stage::Held,
                });
            }
        }
        if self.notes.iter().filter(|n| n.open()).count() > 20 {
            return Err(BAD);
        }
        self.focus = out.focus;
        self.last = Some(turn);
        let public = world.encode()?;
        for note in out.secrets {
            if !note.valid()
                || public.contains(&note.fact)
                || history
                    .iter()
                    .chain(&self.staged)
                    .any(|n| n.topic == note.topic)
            {
                return Err(BAD);
            }
            self.staged.push(note);
        }
        let hidden: Vec<_> = history
            .iter()
            .chain(&self.staged)
            .filter(|f| !f.fact.is_empty())
            .map(|f| &f.fact)
            .chain(self.notes.iter().map(|n| &n.idea))
            .chain(&self.focus)
            .collect();
        if hidden.iter().any(|s| public.contains(*s)) {
            return Err(BAD);
        }
        for entry in out.entries {
            let text = serde_json::to_string(&entry).map_err(|_| BAD)?;
            if hidden.iter().any(|s| text.contains(*s)) {
                return Err(BAD);
            }
            if append(world, &entry).is_some() {
                self.additions.push(entry);
            }
        }
        Ok(())
    }
}

// A stratified set of older recaps keeps the beginning and the middle in
// reach without scanning every original message or inflating each story turn.
fn timeline(db: &Connection, book: &str, turn: u32) -> Result<Vec<(u32, String)>> {
    let mut query = db.prepare(
        "SELECT s.recap FROM turns t JOIN scenes s ON t.scene=s.id
         WHERE t.book=?1 AND t.ordinal=?2",
    )?;
    let sample = turn.min(24);
    let mut rows = vec![];
    for i in 0..=sample {
        let n = (u64::from(i) * u64::from(turn) / u64::from(sample.max(1))) as u32;
        rows.push((n, query.query_row(params![book, n], |r| r.get(0))?));
    }
    Ok(rows)
}

#[uniffi::export]
impl StoryStore {
    pub fn plan_dream(&self, revision: String, mode: DreamMode) -> Result<Option<Arc<DreamPlan>>> {
        let snapshot = self.snapshot()?;
        if snapshot.revision != revision {
            return Err(StoryError::Conflict);
        }
        if snapshot.opening.is_none() {
            return Ok(None);
        }
        let turn = snapshot.turn_count;
        let world = snapshot.world.ok_or(StoryError::WrongStage)?;
        self.current(&revision, |db, book| {
            let state = live(db, book)?;
            if !mode.due(&state, turn) {
                return Ok(None);
            }
            let recaps = json!(timeline(db, book, turn)?);
            let recent: Vec<_> = snapshot.messages.iter().rev().take(8).rev()
                .map(|m| (&m.role, m.content.chars().take(1200).collect::<String>()))
                .collect();
            let mut focus = format!("{}\n{recaps}\n{}", world.timeline.summary, json!(recent));
            let titles: Vec<_> = world.pages.iter().filter(|p| focus.contains(&p.title))
                .map(|p| p.title.clone()).collect();
            let view = crate::memory::selected(&world, &titles)?;
            let ideas: Vec<_> = state.notes.iter().filter(|n| n.open()).collect();
            let current = json!({"focus":state.focus,"ideas":ideas});
            let mut data = format!(
                "現在の設定\n{}\nターン{turn}までの場面抜粋\n{recaps}\n直近の会話\n{}\n当面の方針と継続中の案\n{current}",
                view.context()?, json!(recent)
            );
            data.push_str(&crate::agenda::context(db, book, turn, &world, &mut focus)?);
            for page in &world.pages {
                focus.push('\n');
                focus.push_str(&page.title);
            }
            data.push_str(&crate::people::context(db, book, turn, &world, &focus, false)?);
            data.push_str(&crate::secrets::context(db, book, turn, &focus, false)?);
            data.push_str(&crate::StoryJournal::context(db, book, turn)?);
            let request = Generation {
                instructions: PLAN.into(),
                input: vec![StoryMessage::user(data)],
            };
            Ok(Some(Arc::new(DreamPlan { request, turn, revision: revision.clone() })))
        })
    }

    pub fn finish_dream(&self, plan: Arc<DreamPlan>, response: String) -> Result<()> {
        if response.len() > 65536 {
            return Err(BAD);
        }
        let out: Output =
            serde_json::from_str(crate::world::json_body(&response).map_err(|_| BAD)?)
                .map_err(|_| BAD)?;
        // Revision guards scene and settings changes. A second result from the
        // same milestone cannot win even though planning preserves the revision.
        self.current(&plan.revision, |db, book| {
            let mut state = live(db, book)?;
            if state.last == Some(plan.turn) {
                return Err(StoryError::Conflict);
            }
            let world = World::decode(db.query_row(
                "SELECT world FROM books WHERE id=?1",
                [book],
                |r| r.get(0),
            )?)?;
            state.revise(
                out,
                plan.turn,
                &world,
                crate::secrets::events(db, book, plan.turn)?,
            )?;
            write(db, book, &state)
        })
    }
}
