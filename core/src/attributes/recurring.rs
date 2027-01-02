//! The active turn path owns both the next occurrence and the results.
//! Only dice samples and a correction for the narrator survive a failed draft.
use super::{AttributeValue, Item, WORLD, attached, valid};
use crate::{Result, StoryError, StoryStore, World, dice, valid_time};
use rusqlite::{Connection, OptionalExtension, params};
use serde::{Deserialize, Serialize};
use std::{
    collections::HashMap,
    sync::{Arc, Mutex},
};

mod run;
pub(super) use run::Run;

const INVALID: StoryError = StoryError::TimelineMismatch;
pub(crate) const GUIDE: &str = r#"
本編や演出で継続する契約・周期的な仕組みが確定したら、単発のeventsと区別し【記録】のrecurring配列に登録。例は架空。
{"op":"schedule","page":"対象ページid","name":"白鹿亭の宿代","public":true,"next":"0042-04-01 07:00","every":1,"unit":"day","action":{"kind":"add","item":"旅費","delta":-30},"until":"チェックアウトまで"}
同じpageとnameで全置換。条件終了・解約時は {"op":"cancel","page":"対象ページid","name":"白鹿亭の宿代"}。変更は今回の終了時点から有効。nextは末尾atより未来の初回。unitはhour/day/week/month、everyは正整数。untilは任意の終了条件（成立したらcancel）、endは任意の最終日時（含む）。実行条件は任意のwhen:{"item":"状態名","is":"滞在中"}。itemは同じpageの属性名（今回新設も可）、世界全体はpage:"@world"。
actionは数値や財布のadd（上限下限で止まる）、状態の{"kind":"set","item":"勤務","label":"出勤"}、出来事の{"kind":"event","stop":true}（判断が必要な時true）、登録済みの世界の抽選表の{"kind":"draw","table":"夜襲","stop_on":"狼が来る"}（stop_onは任意の結果名）。表の結果を自分で決めない。非公開の処理はpublic:falseで非公開項目だけに適用。非公開の名前・条件・抽選結果・予定は本文や公開情報に出さない。
継続中の定期処理は端末が時刻順に自動適用。再登録・events・pay・add・set・ダイス等で二重計上しない。料金不足は最初の払えない時刻、判断の必要な出来事はその時刻をatにして止め、必ずpauseに本文から引用し、借金・立替・その後の行動を決めない。未払い分の自動再請求はない。定期処理以外の変更はその後に行う。
"#;

#[derive(Debug, Default)]
pub(crate) struct Draft {
    pub correction: Option<String>,
    pub(super) corrected_at: Option<String>,
    pub(super) expected: Vec<String>,
    pub(crate) skip_draws: bool,
    pub(crate) keep_changes: bool,
    draws: HashMap<(usize, String), (u32, String)>,
}
pub(crate) type Session = Arc<Mutex<Draft>>;

#[derive(Default)]
pub(crate) struct Patch {
    pub edits: Vec<Edit>,
    pub conditions: super::conditions::Patch,
    pub paused: bool,
    pub session: Session,
}

#[derive(Deserialize)]
#[serde(tag = "op", rename_all = "snake_case", deny_unknown_fields)]
pub(crate) enum Edit {
    Schedule(Box<Rule>),
    Cancel { page: String, name: String },
}

#[derive(Debug, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
enum Unit {
    Hour,
    Day,
    Week,
    Month,
}

#[derive(Debug, Serialize, Deserialize)]
#[serde(tag = "kind", rename_all = "snake_case", deny_unknown_fields)]
enum Action {
    Add {
        item: String,
        delta: i64,
    },
    Set {
        item: String,
        label: String,
    },
    Event {
        stop: bool,
    },
    Draw {
        table: String,
        stop_on: Option<String>,
    },
}

#[derive(Debug, Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
struct Guard {
    item: String,
    is: String,
}

#[derive(Debug, Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
pub(crate) struct Rule {
    page: String,
    name: String,
    public: bool,
    next: String,
    every: u32,
    unit: Unit,
    action: Action,
    when: Option<Guard>,
    until: Option<String>,
    end: Option<String>,
}

// Preserve the original day through short months, e.g. Jan 31 → Feb 28 → Mar 31.
#[derive(Serialize, Deserialize)]
struct Scheduled {
    rule: Rule,
    anchor: u32,
}

impl Scheduled {
    fn advance(&mut self) {
        let r = &mut self.rule;
        let t = &r.next;
        let num = |a, b| t[a..b].parse::<u32>().unwrap();
        let (mut y, mut m, mut d, mut h) = (num(0, 4), num(5, 7), num(8, 10), num(11, 13));
        match r.unit {
            Unit::Month => {
                let months = m - 1 + r.every;
                y += months / 12;
                m = months % 12 + 1;
                d = self.anchor.min(crate::timeline::month_days(y, m));
            }
            _ => {
                h += r.every
                    * match r.unit {
                        Unit::Hour => 1,
                        Unit::Week => 168,
                        _ => 24,
                    };
                d += h / 24;
                h %= 24;
                while d > crate::timeline::month_days(y, m) && y <= 9999 {
                    d -= crate::timeline::month_days(y, m);
                    m += 1;
                    if m == 13 {
                        y += 1;
                        m = 1;
                    }
                }
            }
        }
        let next = format!("{y:04}-{m:02}-{d:02} {h:02}{}", &t[13..]);
        r.next = if y > 9999 || r.end.as_ref().is_some_and(|end| next > *end) {
            String::new()
        } else {
            next
        };
    }
}

#[derive(Debug, uniffi::Record)]
pub struct PublicSchedule {
    pub page_id: Option<String>,
    pub name: String,
    pub detail: String,
    pub cycle: String,
    pub next: String,
}

#[derive(Debug, uniffi::Record)]
pub struct ScheduleSnapshot {
    pub upcoming: Vec<PublicSchedule>,
    pub results: Vec<String>,
}

impl Rule {
    fn field(&self, items: &[Item], name: &str) -> Result<usize> {
        items
            .iter()
            .position(|a| a.page == self.page && a.name == name && a.public == self.public)
            .ok_or(INVALID)
    }
    fn validate(&self, world: &World, items: &[Item], tables: &dice::Tables) -> Result<()> {
        if !attached(world, &self.page)
            || !valid(&self.name, 40)
            || !valid_time(&self.next)
            || self.next <= world.timeline.at
            || !(1..=9999).contains(&self.every)
            || self
                .end
                .as_ref()
                .is_some_and(|end| !valid_time(end) || end < &self.next)
            || self.until.as_ref().is_some_and(|until| !valid(until, 80))
        {
            return Err(INVALID);
        }
        let value = |name: &str| self.field(items, name).map(|i| &items[i].value);
        let accepts = |name: &str, label: &String| matches!(value(name), Ok(AttributeValue::State{choices,..}) if choices.contains(label));
        if let Some(g) = &self.when
            && !accepts(&g.item, &g.is)
        {
            return Err(INVALID);
        }
        let allowed = match &self.action {
            Action::Add { item, delta } => {
                *delta != 0
                    && matches!(
                        value(item)?,
                        AttributeValue::Number { .. } | AttributeValue::Money { .. }
                    )
            }
            Action::Set { item, label } => accepts(item, label),
            Action::Event { stop } => !stop || self.public,
            Action::Draw { table, stop_on } => tables.get(table).is_some_and(|t| {
                stop_on
                    .as_ref()
                    .is_none_or(|s| self.public && t.has_result(s))
            }),
        };
        if !allowed {
            return Err(INVALID);
        }
        Ok(())
    }

    fn describe(&self, items: &[Item]) -> Result<PublicSchedule> {
        let mut detail = match &self.action {
            Action::Add { item, delta } => {
                let unit = match &items[self.field(items, item)?].value {
                    AttributeValue::Number { unit, .. } => unit,
                    AttributeValue::Money { currency, .. } => currency,
                    _ => return Err(INVALID),
                };
                format!("{item} {delta:+}{unit}")
            }
            Action::Set { item, label } => format!("{item} → {label}"),
            Action::Event { stop } => if *stop {
                "判断が必要な出来事"
            } else {
                "定期イベント"
            }
            .into(),
            Action::Draw { table, .. } => format!("抽選表「{table}」"),
        };
        if let Some(g) = &self.when {
            detail += &format!("・{}が「{}」の間", g.item, g.is);
        }
        if let Some(until) = &self.until {
            detail += &format!("・{until}");
        }
        if let Some(end) = &self.end {
            detail += &format!("・{end}まで");
        }
        let singular = self.every == 1;
        let (one, many) = match self.unit {
            Unit::Hour => ("毎時", "時間"),
            Unit::Day => ("毎日", "日"),
            Unit::Week => ("毎週", "週"),
            Unit::Month => ("毎月", "か月"),
        };
        let cycle = if singular {
            one.to_owned()
        } else {
            format!("{}{many}ごと", self.every)
        };
        Ok(PublicSchedule {
            page_id: (self.page != WORLD).then(|| self.page.clone()),
            name: self.name.clone(),
            detail,
            cycle,
            next: self.next.clone(),
        })
    }
}

#[derive(Default, Serialize, Deserialize)]
struct Snapshot {
    active: Vec<Scheduled>,
    results: Vec<String>,
    hidden: Vec<String>,
}

fn read(db: &Connection, book: &str, through: u32) -> Result<Snapshot> {
    let row = db
        .query_row(
            "SELECT t.ordinal,r.data FROM turns t JOIN scene_recurring r ON r.scene=t.scene
        WHERE t.book=?1 AND t.ordinal<=?2 ORDER BY t.ordinal DESC LIMIT 1",
            params![book, through],
            |r| Ok((r.get::<_, u32>(0)?, r.get::<_, String>(1)?)),
        )
        .optional()?;
    let Some((ordinal, data)) = row else {
        return Ok(Snapshot::default());
    };
    let mut state: Snapshot = serde_json::from_str(&data).map_err(|_| StoryError::Storage)?;
    if ordinal != through {
        state.results.clear();
        state.hidden.clear();
    }
    Ok(state)
}

pub(super) fn context(db: &Connection, book: &str, through: u32, world: &World) -> Result<String> {
    let state = read(db, book, through)?;
    let rules: Vec<_> = state
        .active
        .iter()
        .map(|s| &s.rule)
        .filter(|r| attached(world, &r.page))
        .collect();
    if rules.is_empty() && state.hidden.is_empty() && state.results.is_empty() {
        return Ok(String::new());
    }
    Ok(format!(
        "\n定期処理（語り手専用。public:falseは伏せる）\n{}",
        serde_json::json!({"active":rules,"previous":state.results,"private":state.hidden})
    ))
}

pub(crate) fn forecast(
    db: &Connection,
    book: &str,
    through: u32,
    world: &World,
    end: &str,
) -> Result<String> {
    let mut state = read(db, book, through)?;
    state.active.retain(|s| attached(world, &s.rule.page));
    if state.active.is_empty() {
        return Ok(String::new());
    }
    state.results.clear();
    state.hidden.clear();
    let mut engine = super::conditions::Engine::load(db, book, through, world)?;
    engine.goods = crate::inventory::actual(db, book, through)?;
    Run::forecast(state, super::read(db, book, through)?.1, end, &mut engine)
}

pub(crate) fn visible(db: &Connection, book: &str, through: u32) -> Result<ScheduleSnapshot> {
    let state = read(db, book, through)?;
    let items = super::read(db, book, through)?.1;
    let mut upcoming = state
        .active
        .iter()
        .filter(|s| s.rule.public)
        .map(|s| s.rule.describe(&items))
        .collect::<Result<Vec<_>>>()?;
    upcoming.sort_by(|a, b| a.next.cmp(&b.next));
    Ok(ScheduleSnapshot {
        upcoming,
        results: state.results,
    })
}

#[uniffi::export]
impl StoryStore {
    pub fn schedules(&self, revision: String, through: u32) -> Result<ScheduleSnapshot> {
        self.current(&revision, |db, book| visible(db, book, through))
    }
}
