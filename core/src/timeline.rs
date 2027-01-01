use super::{Result, StoryError};
use serde::{Deserialize, Serialize};
use std::collections::BTreeMap;

// The values belong to the story. Fixed-width local timestamps compare in
// chronological order without a real-world timezone or wall clock.
#[derive(Clone, Debug, Default, PartialEq, Eq, Serialize, Deserialize, uniffi::Record)]
pub struct Timeline {
    #[serde(default)]
    pub at: String,
    #[serde(default, skip_serializing_if = "String::is_empty")]
    pub era: String,
    #[serde(default)]
    pub summary: String,
    #[serde(default)]
    pub rules: Vec<RuleChange>,
}

#[derive(Clone, Debug, PartialEq, Eq, Serialize, Deserialize, uniffi::Record)]
pub struct RuleChange {
    pub topic: String,
    pub previous: String,
    pub next: String,
    pub decided: String,
    pub starts: String,
}

#[derive(Debug, PartialEq, Eq, uniffi::Record)]
pub struct ActiveRule {
    pub topic: String,
    pub text: String,
}

pub(crate) const CLOCK_GUIDE: &str = r#"作中日時は現実の時計を使わず半角の YYYY-MM-DD HH:MM（24時間制、4桁の年、月日は通常の暦）で揃えます。年は作中の数字をそのままゼロ埋めし、年号を日時の値に混ぜません。月末や「来月から」は具体的な日時に換算し、日付からの施行は00:00。既に日時があればそこから続け、年越しでは年を1増やします。本文や設定集で年を書くときはtimeline.eraの呼称を数字の前に付け、先頭のゼロは省きます。年号が空なら独自の年号を付けません。
正式に決定した規則の変更は rules に {"topic":"対象の名前","previous":"変更前の規則","next":"変更後の規則","decided":"0318-03-30 12:00","starts":"0318-04-01 00:00"} の形式で記録。決定日時と施行日時を区別し、同じ規則は同じtopicを使用。これは形式例であり物語にない事実は加えません。
"#;

#[uniffi::export]
pub fn valid_time(value: &str) -> bool {
    if value.len() != 16
        || !value.bytes().enumerate().all(|(i, b)| match i {
            4 | 7 => b == b'-',
            10 => b == b' ',
            13 => b == b':',
            _ => b.is_ascii_digit(),
        })
    {
        return false;
    }
    let num = |i, j| value[i..j].parse::<u32>().unwrap_or_default();
    let year = num(0, 4);
    let days = month_days(year, num(5, 7));
    year != 0 && (1..=days).contains(&num(8, 10)) && num(11, 13) < 24 && num(14, 16) < 60
}

pub(crate) fn month_days(year: u32, month: u32) -> u32 {
    let leap = year.is_multiple_of(4) && (!year.is_multiple_of(100) || year.is_multiple_of(400));
    match month {
        2 if leap => 29,
        2 => 28,
        4 | 6 | 9 | 11 => 30,
        1 | 3 | 5 | 7 | 8 | 10 | 12 => 31,
        _ => 0,
    }
}

impl Timeline {
    pub(crate) fn validate(&self) -> Result<()> {
        if ((!self.at.is_empty() || !self.rules.is_empty()) && !valid_time(&self.at))
            || self.era.trim() != self.era
            || self.era.chars().count() > 24
            || self.era.chars().any(char::is_control)
            || self.summary.chars().count() > 4000
            || self.rules.len() > 256
        {
            return Err(StoryError::InvalidWorld);
        }
        let mut changes = std::collections::HashSet::new();
        for r in &self.rules {
            if !valid_time(&r.decided)
                || !valid_time(&r.starts)
                || r.decided > r.starts
                || r.decided > self.at
                || r.topic.trim().is_empty()
                || r.topic.trim() != r.topic
                || r.topic.chars().count() > 80
                || [&r.previous, &r.next]
                    .iter()
                    .any(|s| s.trim().is_empty() || s.chars().count() > 1000)
                || !changes.insert((&r.topic, &r.starts))
            {
                return Err(StoryError::InvalidWorld);
            }
        }
        Ok(())
    }

    // At any instant pick the last effective change, or the old value
    // of the first upcoming change if none has taken effect yet.
    fn active(&self) -> Vec<ActiveRule> {
        let mut groups = BTreeMap::new();
        for change in &self.rules {
            groups
                .entry(&change.topic)
                .or_insert_with(Vec::new)
                .push(change);
        }
        groups
            .into_iter()
            .map(|(topic, mut group)| {
                group.sort_by_key(|r| &r.starts);
                let text = group
                    .iter()
                    .rev()
                    .find(|r| r.starts <= self.at)
                    .map_or(&group[0].previous, |r| &r.next);
                ActiveRule {
                    topic: topic.clone(),
                    text: text.clone(),
                }
            })
            .collect()
    }

    pub(crate) fn guidance(&self) -> String {
        if self.at.is_empty() {
            return String::new();
        }
        let mut text = format!(
            "\n場面開始時の作中日時は{}。この時点で有効な規則（過去の記述より優先）\n",
            self.at
        );
        for rule in self.active() {
            text.push_str(&format!("・{}　{}\n", rule.topic, rule.text));
        }
        for r in self.rules.iter().filter(|r| r.starts > self.at) {
            text.push_str(&format!(
                "・{}　{}以降に限り「{}」に変更\n",
                r.topic, r.starts, r.next
            ));
        }
        text
    }
}

#[uniffi::export]
pub fn story_date(value: &str, era: &str) -> String {
    if !valid_time(value) {
        return value.to_owned();
    }
    let number = |a, b| value[a..b].trim_start_matches('0');
    format!(
        "{era}{}年{}月{}日 {}",
        number(0, 4),
        number(5, 7),
        number(8, 10),
        &value[11..]
    )
}

#[uniffi::export]
pub fn valid_timeline(timeline: Timeline) -> bool {
    timeline.validate().is_ok()
}

#[uniffi::export]
pub fn active_rules(timeline: Timeline) -> Vec<ActiveRule> {
    timeline.active()
}
