use super::{
    Generation, Result, StoryError, StoryMessage, StorySnapshot, StoryStore, TURN_LIMIT, world,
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
    revision: String,
    request: Generation,
    operation: Operation,
}

#[uniffi::export]
impl PendingTurn {
    pub fn request(&self) -> Generation {
        self.request.clone()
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
    fn scene_request(&self) -> Result<Generation> {
        let mut request = world::scene(self.world.as_ref().ok_or(StoryError::WrongStage)?)?;
        if let Some(opening) = &self.opening {
            request.input.push(StoryMessage {
                role: "assistant".into(),
                content: opening.clone(),
            });
        }
        Ok(request)
    }

    fn pending(self, request: Generation, operation: Operation) -> Arc<PendingTurn> {
        Arc::new(PendingTurn {
            revision: self.revision,
            request,
            operation,
        })
    }
}

#[uniffi::export]
impl StoryStore {
    pub fn prepare_opening(&self, revision: String) -> Result<Arc<PendingTurn>> {
        let state = self.checked(&revision)?;
        if state.opening.is_some() {
            return Err(StoryError::WrongStage);
        }
        let request = state.scene_request()?;
        Ok(state.pending(request, Operation::Opening))
    }

    pub fn prepare(&self, revision: String, prompt: String) -> Result<Arc<PendingTurn>> {
        let prompt = prompt.trim();
        if prompt.is_empty() {
            return Err(StoryError::Empty);
        }
        let mut state = self.checked(&revision)?;
        if state.opening.is_none() {
            return Err(StoryError::WrongStage);
        }
        if state.messages.len() / 2 >= TURN_LIMIT as usize {
            return Err(StoryError::Limit);
        }
        let mut request = state.scene_request()?;
        request.input.append(&mut state.messages);
        request.input.push(StoryMessage::user(prompt.into()));
        Ok(state.pending(request, Operation::Append(prompt.into())))
    }

    pub fn rewrite(&self, revision: String) -> Result<Arc<PendingTurn>> {
        let mut state = self.checked(&revision)?;
        if state.opening.is_none() {
            return Err(StoryError::WrongStage);
        }
        if state.messages.is_empty() {
            state.opening = None;
            let request = state.scene_request()?;
            return Ok(state.pending(request, Operation::Opening));
        }
        let mut request = state.scene_request()?;
        state.messages.pop();
        request.input.append(&mut state.messages);
        Ok(state.pending(request, Operation::Rewrite))
    }

    pub fn suggest(&self, revision: String) -> Result<Generation> {
        let state = self.checked(&revision)?;
        if state.opening.is_none() {
            return Err(StoryError::WrongStage);
        }
        let mut request = state.scene_request()?;
        request.instructions = "日本語の対話型物語でユーザーが演じるplayerの次の台詞や行動を提案します。物語の続きを書いたり行動の結果を決めたりしません。状況と口調に合う、目的や展開が異なる候補を3つ、各80字以内で返してください。説明や見出し、番号は付けず、出力は文字列3つのJSON配列だけにします。".into();
        request.input.extend(state.messages);
        request.input.push(StoryMessage::user(
            "この場面で私が言う台詞や取る行動の候補をください。".into(),
        ));
        Ok(request)
    }

    pub fn commit(&self, pending: Arc<PendingTurn>, reply: String) -> Result<StorySnapshot> {
        if reply.trim().is_empty() {
            return Err(StoryError::Empty);
        }
        self.change(&pending.revision, |tx, state| {
            let book = state.world_id.as_ref().ok_or(StoryError::WrongStage)?;
            let count = (state.messages.len() / 2) as i64;
            match &pending.operation {
                Operation::Opening => {
                    tx.execute(
                        "UPDATE books SET opening=?1,opening_world=world WHERE id=?2",
                        params![reply, book],
                    )?;
                }
                Operation::Append(prompt) => {
                    tx.execute(
                        "INSERT INTO turns SELECT id,?2,?3,?4,world FROM books WHERE id=?1",
                        params![book, count + 1, prompt, reply],
                    )?;
                }
                Operation::Rewrite => {
                    if tx.execute(
                        "UPDATE turns SET reply=?1,context=(SELECT world FROM books WHERE id=?2)
                         WHERE book=?2 AND ordinal=?3",
                        params![reply, book, count],
                    )? != 1
                    {
                        return Err(StoryError::Conflict);
                    }
                }
            }
            tx.execute("UPDATE books SET modified=unixepoch() WHERE id=?1", [book])?;
            Ok(())
        })
    }
}

#[uniffi::export]
pub fn parse_suggestions(text: String) -> Result<Vec<String>> {
    let raw = world::json_body(&text).map_err(|_| StoryError::InvalidSuggestions)?;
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

#[uniffi::export]
pub fn direct_scene(mut request: Generation, acting: Acting, mismatch: Mismatch) -> Generation {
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
            Mismatch::Ask=>"入力した行動が確定した設定と矛盾する場合だけ、本文の代わりに先頭に【確認】と付けて短い確認の質問だけを返してください。通常はこの印を付けません。",
        });
    }
    request
}
