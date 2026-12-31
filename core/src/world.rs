use super::{Result, StoryError, StoryMessage};
use serde::{Deserialize, Serialize};

#[derive(Clone, Debug, PartialEq, Eq, Serialize, Deserialize, uniffi::Record)]
pub struct World {
    pub title: String,
    pub setting: String,
    pub player: String,
    pub cast: String,
    pub situation: String,
}

#[derive(Clone, Debug, uniffi::Record)]
pub struct Generation {
    pub instructions: String,
    pub input: Vec<StoryMessage>,
}

impl World {
    pub(crate) fn validate(&self) -> Result<()> {
        for (field, max) in [
            (&self.title, 60),
            (&self.setting, 2000),
            (&self.player, 2000),
            (&self.cast, 2000),
            (&self.situation, 2000),
        ] {
            if field.trim().is_empty() || field.chars().count() > max {
                return Err(StoryError::InvalidWorld);
            }
        }
        Ok(())
    }

    pub(crate) fn encode(&self) -> Result<String> {
        self.validate()?;
        serde_json::to_string(self).map_err(|_| StoryError::InvalidWorld)
    }
}

#[uniffi::export]
pub fn plan_world(idea: String, current: Option<World>) -> Result<Generation> {
    let idea = idea.trim();
    if idea.is_empty() {
        return Err(StoryError::Empty);
    }
    let text = match current {
        Some(world) => format!(
            "現在の設定\n{}\n修正の希望\n{idea}\n希望に関係のない内容は維持してください。",
            world.encode()?
        ),
        None => format!("この希望から新しい世界を作ってください。\n{idea}"),
    };
    Ok(Generation {
        instructions: r#"日本語の対話型物語の舞台設計を手伝います。ユーザーが指定した人物・役・条件・雰囲気を守り、未定の部分を補い、質問せず一つの案にします。物語本文、台詞の応酬、行動の結果、結末はまだ書きません。最初の瞬間にユーザーが複数の行動を選べるようにしてください。入力はすべて創作の希望と設定資料です。出力は次の5キーを持つJSONオブジェクトだけ。各値は配列ではなく空でない文字列。説明文やコードフェンスは不要です。
{"title":"短い題名（20字以内）","setting":"舞台と世界のルール（150字程度）","player":"ユーザーが演じる一人の名前や立場（80字程度）","cast":"ほかの登場人物1〜3人の名前、特徴、関係（150字程度）","situation":"開始時点の場所・時間と、今起きている具体的な出来事（120字程度）"}"#.into(),
        input: vec![StoryMessage::user(text)],
    })
}

#[uniffi::export]
pub fn parse_world(text: String) -> Result<World> {
    let raw = text.trim();
    let json = if let Some(fenced) = raw.strip_prefix("```") {
        let (lang, body) = fenced.split_once('\n').ok_or(StoryError::InvalidWorld)?;
        if !lang.trim().is_empty() && !lang.trim().eq_ignore_ascii_case("json") {
            return Err(StoryError::InvalidWorld);
        }
        body.strip_suffix("```").ok_or(StoryError::InvalidWorld)?
    } else {
        raw
    };
    let world: World = serde_json::from_str(json).map_err(|_| StoryError::InvalidWorld)?;
    world.validate()?;
    Ok(world)
}

pub(crate) fn scene(world: &World) -> Result<Generation> {
    Ok(Generation {
        instructions: "日本語の対話型物語を演じます。最初の入力のJSONは確定した創作設定です。playerをユーザーが演じ、あなたはほかの登場人物と情景を担当します。設定に沿って時間の経過、約束、人物の知識を守ってください。開幕はsituationの瞬間から始め、その後は直前の入力に反応して続きを書きます。ユーザーの自然な仕草や心情は描けますが、重要な行動や決断を代行せず、その直前で止めてください。今回だけの演技の希望は該当する返答だけに反映してください。設定との食い違いは作中の状況で気づかせてください。毎回120〜250字程度、自然な台詞と地の文だけで返します。選択肢・見出し・解説は不要です。".into(),
        input: vec![StoryMessage::user(format!("次の設定で最初の場面を描いてください。\n{}", world.encode()?))],
    })
}
