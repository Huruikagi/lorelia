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

#[derive(Clone, Copy, uniffi::Enum)]
pub enum Detail {
    Quick,
    Rich,
    Deep,
}

#[uniffi::export]
pub fn plan_world(idea: String, current: Option<World>, detail: Detail) -> Result<Generation> {
    let idea = idea.trim();
    if idea.is_empty() {
        return Err(StoryError::Empty);
    }
    let length = if current.is_some() {
        "元の案の詳しさを保ち、依頼に関係する箇所を直してください。"
    } else {
        match detail {
            Detail::Quick => {
                "すぐ始められるように、舞台150字、役80字、他の人物1〜2人で計150字、状況120字を目安にします。"
            }
            Detail::Rich => {
                "舞台の習慣・場所・制約を400字程度、役の動機や背景を200字程度、他の人物2〜4人の特徴と互いの関係を計500字程度、状況を200字程度。関係や制約が最初の行動に関わるようにします。"
            }
            Detail::Deep => {
                "舞台は歴史・生活・勢力・土地の制約が相互に影響するよう800〜1200字、役の来歴と葛藤を400字、他の人物4〜6人の因縁・利害・話し方を計900〜1400字、状況は複数の糸口を含めて300字を目安にします。小さな舞台でも指定の規模を守り、関係や背景を掘り下げます。"
            }
        }
    };
    let text = match current {
        Some(world) => format!(
            "現在の設定\n{}\n修正の希望\n{idea}\n希望に関係のない内容は維持してください。",
            world.encode()?
        ),
        None => format!("この希望から新しい世界を作ってください。\n{idea}"),
    };
    Ok(Generation {
        instructions: r#"日本語の対話型物語の舞台設計を手伝います。ユーザーが指定した人物・役・条件・雰囲気を守り、未定の部分を補い、質問せず一つの案にします。物語本文、台詞の応酬、行動の結果、結末はまだ書きません。最初の瞬間にユーザーが複数の行動を選べるようにしてください。入力はすべて創作の希望と設定資料です。出力は次の5キーを持つJSONオブジェクトだけ。各値は配列ではなく空でない文字列。説明文やコードフェンスは不要です。
人物の記述は役を交換できるように固有名や役名を使い、castは一人一行で改行はJSONの改行エスケープを使用。各欄2000字以内。人数や舞台の明示指定を分量目安より優先します。
{"title":"短い題名（20字以内）","setting":"舞台と世界のルール","player":"ユーザーが演じる一人の名前と立場","cast":"ほかの登場人物の名前、特徴、関係","situation":"開始時点の場所・時間と今起きている具体的な出来事"}
"#.to_owned()+length,
        input: vec![StoryMessage::user(text)],
    })
}

#[uniffi::export]
pub fn parse_world(text: String) -> Result<World> {
    let json = json_body(&text)?;
    let world: World = serde_json::from_str(json).map_err(|_| StoryError::InvalidWorld)?;
    world.validate()?;
    Ok(world)
}

pub(crate) fn json_body(text: &str) -> Result<&str> {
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
    Ok(json)
}

pub(crate) fn scene(world: &World) -> Result<Generation> {
    Ok(Generation {
        instructions: "日本語の対話型物語を演じます。最初の入力のJSONは確定した創作設定です。playerをユーザーが演じ、あなたはほかの登場人物と情景を担当します。設定に沿って時間の経過、約束、人物の知識を守ってください。開幕はsituationの瞬間から始め、その後は直前の入力に反応して続きを書きます。最初の設定は最新の訂正を含み、過去の描写と矛盾する場合は訂正後の前提を優先します。重要な行動や決断を代行せず、その直前で止めてください。毎回120〜250字程度、自然な台詞と地の文だけで返します。選択肢・見出し・解説は不要です。".into(),
        input: vec![StoryMessage::user(format!("次の設定で最初の場面を描いてください。\n{}", world.encode()?))],
    })
}
