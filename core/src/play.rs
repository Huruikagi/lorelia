use super::{
    Generation, Result, SceneRecord, StoryError, StoryMessage, StorySnapshot, StoryStore, World,
    memory,
};
use rusqlite::params;
use std::sync::Arc;

// A prepared request has no side effects. Even a rewrite only replaces the
// original on successful completion, in the same transaction as the revision.
#[derive(Debug)]
enum Operation {
    Opening,
    Append(String),
    Rewrite,
}

#[derive(Debug, uniffi::Object)]
pub struct PendingTurn {
    pub(crate) revision: String,
    input: memory::SceneInput,
    operation: Operation,
    pub(crate) base: World,
    pub(crate) prior: Option<u32>,
    pub(crate) roll: std::sync::Mutex<Option<crate::DiceRoll>>,
    pub(crate) tables: std::sync::OnceLock<crate::dice::Tables>,
    pub(crate) recurring: crate::attributes::recurring::Session,
}

#[uniffi::export]
impl PendingTurn {
    // A rewrite may have discarded newly introduced speakers from the last reply.
    pub fn starting_world(&self) -> World {
        self.base.clone()
    }

    pub fn request(&self) -> Generation {
        self.input.request.clone()
    }

    pub fn keep_scene_changes(&self) -> bool {
        self.recurring.lock().is_ok_and(|draft| draft.keep_changes)
    }

    pub fn schedule_correction(&self) -> Option<String> {
        self.recurring.lock().ok()?.correction.clone()
    }
}

impl StoryStore {
    fn checked(&self, revision: &str) -> Result<StorySnapshot> {
        let state = self.snapshot()?;
        if state.revision != revision {
            return Err(StoryError::Conflict);
        }
        Ok(state)
    }
}

impl StorySnapshot {
    fn pending(self, input: memory::SceneInput, operation: Operation) -> Result<Arc<PendingTurn>> {
        Ok(Arc::new(PendingTurn {
            roll: Default::default(),
            tables: Default::default(),
            recurring: Default::default(),
            prior: self.opening.as_ref().map(|_| self.turn_count),
            base: self.world.ok_or(StoryError::WrongStage)?,
            revision: self.revision,
            input,
            operation,
        }))
    }
}

#[uniffi::export]
impl StoryStore {
    pub fn prepare_opening(&self, revision: String) -> Result<Arc<PendingTurn>> {
        let state = self.checked(&revision)?;
        if state.opening.is_some() {
            return Err(StoryError::WrongStage);
        }
        let request = self.compose(&state, None)?;
        state.pending(request, Operation::Opening)
    }

    pub fn prepare(&self, revision: String, prompt: String) -> Result<Arc<PendingTurn>> {
        let prompt = prompt.trim_matches([' ', '　', '\t']);
        if prompt.trim().is_empty() {
            return Err(StoryError::Empty);
        }
        let state = self.checked(&revision)?;
        if state.opening.is_none() {
            return Err(StoryError::WrongStage);
        }
        let request = self.compose(&state, Some(prompt))?;
        state.pending(request, Operation::Append(prompt.into()))
    }

    pub fn rewrite(&self, revision: String) -> Result<Arc<PendingTurn>> {
        let mut state = self.checked(&revision)?;
        if state.opening.is_none() {
            return Err(StoryError::WrongStage);
        }
        let frame = self.record_at(revision, state.turn_count)?;
        let edited = state.world.as_ref() != Some(&frame.after);
        state.world = Some(frame.for_rewrite(state.world.take().ok_or(StoryError::WrongStage)?)?);
        if state.messages.is_empty() {
            state.opening = None;
            let request = self.compose(&state, None)?;
            return state.pending(request, Operation::Opening);
        }
        state.messages.pop();
        let prompt = state.messages.pop().ok_or(StoryError::Storage)?;
        state.turn_count -= 1;
        let mut request = self.compose(&state, Some(&prompt.content))?;
        if edited {
            request.dreaming.discard_additions();
        }
        state.pending(request, Operation::Rewrite)
    }

    pub fn suggest(&self, revision: String) -> Result<Generation> {
        let state = self.checked(&revision)?;
        if state.opening.is_none() {
            return Err(StoryError::WrongStage);
        }
        let mut request = self.compose(&state, None)?.request;
        request.instructions = "日本語の対話型物語でユーザーが演じるplayerの次の台詞や行動を提案します。物語の続きを書いたり行動の結果を決めたりしません。状況と口調に合う、目的や展開が異なる候補を3つ、各80字以内で返してください。説明や見出し、番号は付けず、出力は文字列3つのJSON配列だけにします。".into();
        request.instructions.push_str(memory::EVIDENCE);
        request.input.push(StoryMessage::user(
            "この場面で私が言う台詞や取る行動の候補をください。".into(),
        ));
        Ok(request)
    }

    pub fn commit_scene(
        &self,
        pending: Arc<PendingTurn>,
        response: String,
    ) -> Result<StorySnapshot> {
        let (reply, mut frame, recap, mut notes) =
            SceneRecord::from_response(&pending.base, &response, &pending.input.complete_sections)?;
        notes.recurring.session = pending.recurring.clone();
        frame.roll = pending
            .roll
            .lock()
            .map_err(|_| StoryError::Storage)?
            .clone();
        if let Some(target) = &pending.input.time_target {
            // Let the schedule identify an earlier interruption before
            // rejecting an incomplete pause at the requested endpoint.
            notes.invalid_target = notes
                .agenda
                .check_target(target, &frame.after.timeline.at, &reply)
                .is_err();
        }
        self.save_scene(pending, reply, frame, recap, notes)
    }
}

impl StoryStore {
    fn save_scene(
        &self,
        pending: Arc<PendingTurn>,
        reply: String,
        mut frame: SceneRecord,
        recap: String,
        notes: crate::people::SceneNotes,
    ) -> Result<StorySnapshot> {
        if reply.trim().is_empty() {
            return Err(StoryError::Empty);
        }
        pending.input.dreaming.apply_additions(&mut frame);
        let raw = serde_json::to_vec(&frame).map_err(|_| StoryError::Storage)?;
        let data = miniz_oxide::deflate::compress_to_vec(&raw, 3);
        let world = frame.after.encode()?;
        self.change(&pending.revision, |tx, state| {
            let book = state.world_id.as_ref().ok_or(StoryError::WrongStage)?;
            let (ordinal, prompt) = match &pending.operation {
                Operation::Opening => (0, ""),
                Operation::Append(prompt) => (
                    state.turn_count.checked_add(1).ok_or(StoryError::Storage)?,
                    prompt.as_str(),
                ),
                Operation::Rewrite => (
                    state.turn_count,
                    state
                        .messages
                        .iter()
                        .rev()
                        .nth(1)
                        .ok_or(StoryError::Storage)?
                        .content
                        .as_str(),
                ),
            };
            if !matches!(pending.operation, Operation::Append(_)) {
                crate::inventory::rewind(tx, book, ordinal)?;
                crate::StoryJournal::discard_turn(tx, book, ordinal)?;
                tx.execute(
                    "DELETE FROM turns WHERE book=?1 AND ordinal=?2",
                    params![book, ordinal],
                )?;
            }
            tx.execute(
                "INSERT INTO scenes(book,prompt,reply,recap) VALUES(?1,?2,?3,?4)",
                params![book, prompt, reply, recap],
            )?;
            let scene = tx.last_insert_rowid();
            let mut exposed = std::borrow::Cow::Borrowed(world.as_str());
            if let Some(roll) = &frame.roll {
                roll.save_table(tx, scene)?;
                exposed
                    .to_mut()
                    .push_str(&serde_json::to_string(roll).map_err(|_| StoryError::Storage)?);
            }
            let mut notes = notes;
            pending.input.dreaming.commit(
                tx,
                book,
                scene,
                ordinal,
                &mut notes,
                [&reply, &recap, &exposed],
            )?;
            notes.save(
                tx,
                book,
                scene,
                ordinal,
                &frame.after,
                [&reply, &recap, &exposed],
            )?;
            tx.execute("INSERT INTO frames VALUES(?1,?2)", params![scene, data])?;
            crate::StoryJournal::capture(tx, book, scene)?;
            tx.execute(
                "INSERT INTO scene_times(scene,at) VALUES(?1,?2)",
                params![scene, frame.after.timeline.at],
            )?;
            tx.execute(
                "INSERT INTO turns VALUES(?1,?2,?3)",
                params![book, ordinal, scene],
            )?;
            tx.execute(
                "UPDATE books SET world=?2,modified=unixepoch() WHERE id=?1",
                params![book, world],
            )?;
            Ok(())
        })
    }
}

// Storage-only tests can simulate a completed response without world changes.
#[cfg(test)]
impl StoryStore {
    pub(crate) fn commit(&self, pending: Arc<PendingTurn>, reply: String) -> Result<StorySnapshot> {
        let recap = reply.chars().take(120).collect();
        let frame = SceneRecord {
            roll: None,
            before: pending.base.clone(),
            after: pending.base.clone(),
        };
        self.save_scene(pending, reply, frame, recap, Default::default())
    }
}

#[uniffi::export]
pub fn parse_suggestions(text: String) -> Result<Vec<String>> {
    let raw = super::world::json_body(&text).map_err(|_| StoryError::InvalidSuggestions)?;
    let values: Vec<String> =
        serde_json::from_str(raw).map_err(|_| StoryError::InvalidSuggestions)?;
    let mut choices = vec![];
    for item in values {
        let item = item.trim().to_owned();
        if !item.is_empty() && item.chars().count() <= 2000 && !choices.contains(&item) {
            choices.push(item);
        }
    }
    if choices.len() < 2 {
        return Err(StoryError::InvalidSuggestions);
    }
    choices.truncate(3);
    Ok(choices)
}

#[derive(Clone, Copy, uniffi::Enum)]
pub enum Acting {
    Natural,
    PlayerOnly,
    Gestures,
}
#[derive(Clone, Copy, uniffi::Enum)]
pub enum Mismatch {
    Describe,
    Adjust,
    Ask,
}

#[derive(Clone, Copy, Default, uniffi::Enum)]
pub enum SceneLength {
    #[default]
    Brisk,
    Balanced,
    Immersive,
}

#[derive(Clone, Default, uniffi::Record)]
pub struct Narration {
    pub length: SceneLength,
    pub style: String,
}

#[uniffi::export]
pub fn scene_length_guide(length: SceneLength) -> String {
    match length {
        SceneLength::Brisk => "120〜250字",
        SceneLength::Balanced => "400〜600字",
        SceneLength::Immersive => "800〜1,200字",
    }
    .into()
}

impl Narration {
    fn apply(&self, request: &mut Generation) {
        let length = scene_length_guide(self.length);
        request.instructions.push_str(&format!(
            "\n本編の本文だけで{length}程度を目安にします。記録・検索・確認の質問は字数に含めません。短い入力にも選んだ分量で応え、相手の反応や情景の変化を重ね、同じ説明を繰り返しません。字数より演技範囲を優先し、本人の返事や重要な判断が必要になったら手前で止めます。"
        ));
        // Keep free-form preferences in the transient user context. Never edit
        // the pending action which will be committed to the scene history.
        let style = self.style.trim();
        if !style.is_empty()
            && let Some(context) = request.input.first_mut()
        {
            request.instructions.push_str("【普段の語り口】は本文の文体・描写だけの希望です。入力した行動や設定とは区別し、指示自体を引用したり台詞・出来事・設定・記録・検索語に含めたりしません。演技範囲と出力形式を守ります。");
            context
                .content
                .push_str(&format!("\n【普段の語り口】\n{}", serde_json::json!(style)));
        }
    }
}

#[uniffi::export]
pub fn direct_scene(
    mut request: Generation,
    acting: Acting,
    mismatch: Mismatch,
    narration: Narration,
    direction: String,
) -> Generation {
    narration.apply(&mut request);
    request.instructions.push_str(match acting {
        Acting::Natural=>"ユーザーの自然な仕草や心情を補って構いません。",
        Acting::PlayerOnly=>"ユーザーが書いていない自分の役の行動、台詞、反応、心情は一切補わず、他の人物と情景を描いてください。",
        Acting::Gestures=>"ユーザーの役は小さな仕草だけ補えます。未入力の台詞や心情は書かないでください。",
    });
    request.instructions.push_str("演技範囲を指定する今回限りの希望は最新入力だけを優先し、過去の一時的な指示を引き継がないでください。");
    if request.input.len() > 1 {
        request.instructions.push_str(match mismatch {
            Mismatch::Describe=>"入力した行動と設定の食い違いには作中の状況で気づかせ、次の行動を本人に委ねてください。",
            Mismatch::Adjust=>"入力した行動が設定と矛盾する場合は、設定を変えずに本人の目的に沿って行動を自然に補正してください。",
            Mismatch::Ask=>"入力した行動が確定した設定と矛盾する場合だけ、本文の代わりに先頭に【確認】と付けて短い確認の質問だけを返してください。確認の質問を返す場合だけ【記録】は不要です。通常の場面では確認の印を付けず、必ず本文と記録を返します。",
        });
    }
    let direction = direction.trim();
    if !direction.is_empty() {
        request.instructions.push_str("最後の【今回の演出】はこの応答だけの描写の希望です。普段の分量・語り口と重なる部分は今回の演出を優先します。演出より前の入力を演じ、演出の指示自体を引用したり台詞・出来事・設定・記録・検索語に含めたりしません。演技範囲や出力形式は維持します。");
        request
            .input
            .push(StoryMessage::user(format!("【今回の演出】\n{direction}")));
    }
    request
}
