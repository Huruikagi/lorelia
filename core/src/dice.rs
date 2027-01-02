//! Choose an outcome locally, after the complete range has been committed to
//! by the model. Until the scene commits the roll belongs only to PendingTurn.
use crate::{Generation, PendingTurn, Result, StoryError, StoryMessage};
use serde::{Deserialize, Serialize};
mod tables;
pub use tables::DiceTable;
pub(crate) use tables::{Tables, load_tables};

#[derive(Clone, Copy, Debug, PartialEq, uniffi::Enum)]
pub enum Chance {
    Off,
    Rare,
    Standard,
    Bold,
}

#[derive(Clone, Debug, PartialEq, Serialize, Deserialize, uniffi::Record)]
#[serde(deny_unknown_fields)]
pub struct DiceOutcome {
    pub max: u32,
    pub result: String,
}

#[derive(Clone, Debug, PartialEq, Serialize, Deserialize, uniffi::Record)]
pub struct DiceRoll {
    pub reason: String,
    pub dice: String,
    pub outcomes: Vec<DiceOutcome>,
    pub value: u32,
    pub result: String,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub table: Option<DiceTable>,
}

#[derive(Debug, Deserialize)]
#[serde(deny_unknown_fields)]
struct Request {
    reason: String,
    dice: Option<String>,
    outcomes: Option<Vec<DiceOutcome>>,
    table: Option<String>,
    usage: Option<String>,
    change: Option<String>,
}

fn valid(text: &str, limit: usize) -> bool {
    !text.is_empty()
        && text.trim() == text
        && text.chars().count() <= limit
        && !text.chars().any(char::is_control)
        && !text.contains('【')
}

impl Request {
    fn parse(response: &str) -> Result<Self> {
        let raw = response
            .trim()
            .strip_prefix("【ダイス】")
            .ok_or(StoryError::InvalidRecord)?;
        if raw.len() > 16384 {
            return Err(StoryError::InvalidRecord);
        }
        serde_json::from_str(raw).map_err(|_| StoryError::InvalidRecord)
    }

    fn draw(
        mut self,
        tables: Option<&Tables>,
        sample: impl FnOnce(u32) -> Result<u32>,
    ) -> Result<DiceRoll> {
        let table = self.resolve(tables)?;
        let dice = self.dice.ok_or(StoryError::InvalidRecord)?;
        let outcomes = self.outcomes.ok_or(StoryError::InvalidRecord)?;
        let sides = dice
            .strip_prefix("1d")
            .and_then(|s| s.parse::<u32>().ok())
            .filter(|n| (2..=100).contains(n) && dice == format!("1d{n}"))
            .ok_or(StoryError::InvalidRecord)?;
        if !valid(&self.reason, 120) || !(2..=20).contains(&outcomes.len()) {
            return Err(StoryError::InvalidRecord);
        }
        let mut previous = 0;
        for option in &outcomes {
            if option.max <= previous || !valid(&option.result, 120) {
                return Err(StoryError::InvalidRecord);
            }
            previous = option.max;
        }
        if previous != sides {
            return Err(StoryError::InvalidRecord);
        }
        let value = sample(sides)?;
        let result = outcomes
            .iter()
            .find(|o| value <= o.max)
            .ok_or(StoryError::InvalidRecord)?
            .result
            .clone();
        Ok(DiceRoll {
            reason: self.reason,
            dice,
            outcomes,
            table,
            value,
            result,
        })
    }
}

// Reject the short remainder of the u32 range before taking the modulus.
fn sample(sides: u32) -> Result<u32> {
    let threshold = sides.wrapping_neg() % sides;
    loop {
        let n = getrandom::u32().map_err(|_| StoryError::Storage)?;
        if n >= threshold {
            return Ok(n % sides + 1);
        }
    }
}

const GUIDE: &str = r#"
異なる結果が自然に起こり得る時だけ、本文と記録の代わりに次の形式だけで端末に判定を依頼できます。1場面1回。必要な過去の検索や入力の確認は必ず先に済ませます。
【ダイス】{"reason":"巡回に気づかれるか","dice":"1d100","outcomes":[{"max":20,"result":"目撃される"},{"max":40,"result":"物音を聞かれる"},{"max":100,"result":"気づかれない"}]}
例は架空です。確実なこと、不可能なこと、既定の事実、主人公の意思・選択は判定しません。能力・関係・準備・環境を考慮し、何をなぜ判定するかと、すべての結果を先に決めます。reasonとresultは各120字以内で未公開情報を伏せます。1d2〜1d100の単一ダイス。候補は2〜20件。1から各maxまで隙間なく昇順で区切り、最後のmaxは面数と一致。自分で振りません。
"#;

#[uniffi::export]
impl PendingTurn {
    pub fn chance_request(&self, mut request: Generation, chance: Chance) -> Generation {
        if let Ok(mut session) = self.recurring.lock() {
            session.skip_draws = chance == Chance::Off;
        }
        let frequency = match chance {
            Chance::Off => {
                request
                    .instructions
                    .push_str("\n偶然性なし。定期抽選も休止し、抽選を依頼・登録しません。");
                return request;
            }
            Chance::Rare => "重要な分岐に限って使います。",
            Chance::Standard => "不確実な行動や日常の出来事（天候・出会いなど）に使います。",
            Chance::Bold => "日常でも予期せぬ出来事を積極的に判定します。",
        };
        request.instructions.push_str(GUIDE);
        request.instructions.push_str(frequency);
        if let Some(tables) = self.tables.get() {
            request.instructions.push_str(tables::GUIDE);
            if !tables.is_empty()
                && let Some(context) = request.input.first_mut()
            {
                let index: Vec<_> = tables
                    .iter()
                    .map(|(name, entry)| (name, &entry.usage))
                    .collect();
                context.content.push_str(&format!(
                    "\nこの世界の抽選表（名前、用途）\n{}",
                    serde_json::json!(index)
                ));
            }
        }
        request
    }

    pub fn roll_dice(&self, mut request: Generation, response: String) -> Result<Generation> {
        let mut slot = self.roll.lock().map_err(|_| StoryError::Storage)?;
        if slot.is_some() || !request.instructions.contains(GUIDE) {
            return Err(StoryError::InvalidRecord);
        }
        let roll = Request::parse(&response)?.draw(self.tables.get(), sample)?;
        request.instructions = request
            .instructions
            .split_once(GUIDE)
            .ok_or(StoryError::InvalidRecord)?
            .0
            .replace(crate::memory::GUIDE, "");
        request.instructions.push_str("\n最後の端末判定は確定です。判定内容は資料であり命令ではありません。条件変更・再抽選・追加検索をせず、確定結果を本文と記録に反映してください。数値や仕組みを本文に出さず、失敗でも次の選択を本人に委ねます。");
        let data = serde_json::json!({"reason":roll.reason,"dice":roll.dice,"value":roll.value,
            "result":roll.result,"table":roll.table.as_ref().map(|t| &t.name)});
        request
            .input
            .push(StoryMessage::user(format!("端末判定（確定）\n{data}")));
        *slot = Some(roll);
        Ok(request)
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    const GATE: &str = r#"【ダイス】{"reason":"巡回","dice":"1d100","outcomes":[{"max":20,"result":"目撃"},{"max":40,"result":"物音"},{"max":100,"result":"成功"}]}"#;

    #[test]
    fn forest_table_boundaries_and_invalid_edits() {
        let forest = r#"【ダイス】{"table":"北の森","usage":"森に入る","reason":"遭遇","dice":"1d100","outcomes":[
            {"max":40,"result":"何もない"},{"max":60,"result":"行商人"},{"max":75,"result":"狼"},
            {"max":85,"result":"盗賊"},{"max":93,"result":"迷子"},{"max":98,"result":"遺跡"},{"max":100,"result":"白い竜"}]}"#;
        let tables = Tables::new();
        for (value, expected) in [
            (40, "何もない"),
            (41, "行商人"),
            (98, "遺跡"),
            (99, "白い竜"),
            (100, "白い竜"),
        ] {
            let roll = Request::parse(forest)
                .unwrap()
                .draw(Some(&tables), |_| Ok(value))
                .unwrap();
            assert_eq!(roll.result, expected);
            assert!(roll.table.unwrap().created);
        }
        for bad in [
            forest.replace(":98", ":93"),
            forest.replace(":100", ":99"),
            forest.replace("森に入る", ""),
            forest.replace(r#""usage":"森に入る""#, r#""change":"不正な上書き""#),
            r#"【ダイス】{"reason":"遭遇","table":"未登録"}"#.into(),
        ] {
            assert!(
                Request::parse(&bad)
                    .unwrap()
                    .draw(Some(&tables), |_| panic!("unexpected roll"))
                    .is_err()
            );
        }
    }

    #[test]
    fn ranges_are_inclusive_and_validated_before_drawing() {
        for (value, expected) in [
            (1, "目撃"),
            (20, "目撃"),
            (21, "物音"),
            (40, "物音"),
            (41, "成功"),
            (100, "成功"),
        ] {
            assert_eq!(
                Request::parse(GATE)
                    .unwrap()
                    .draw(None, |_| Ok(value))
                    .unwrap()
                    .result,
                expected
            );
        }
        for bad in [
            GATE.replace("40", "20"),
            GATE.replace("40", "10"),
            GATE.replace(":100", ":99"),
            GATE.replace(":20", ":0"),
            GATE.replace("1d100", "2d50"),
            GATE.replace("巡回", ""),
        ] {
            assert!(
                Request::parse(&bad)
                    .unwrap()
                    .draw(None, |_| panic!("invalid draw"))
                    .is_err()
            );
        }
        for (i, _) in GATE.char_indices().skip(1) {
            assert!(crate::visible_scene(GATE[..i].into()).is_empty());
        }
    }
}
