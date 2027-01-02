//! A month of reader-visible records from the active branch only.
use crate::{
    JournalStatus, Result, StoryError, StoryJournal, StoryStore, World, agenda,
    timeline::month_days, valid_time,
};
use rusqlite::{Connection, params};
use serde::Deserialize;
use std::collections::HashSet;

#[derive(Debug, Clone, Copy, PartialEq, Eq, uniffi::Enum)]
pub enum CalendarKind {
    Scene,
    Scheduled,
    Deadline,
    Rule,
}

#[derive(Debug, uniffi::Record)]
pub struct CalendarEntry {
    pub kind: CalendarKind,
    // A day-only deadline has no invented time of day.
    pub at: String,
    pub title: String,
    pub turn: Option<u32>,
    pub thread: Option<String>,
}

#[derive(Debug, uniffi::Record)]
pub struct StoryMonth {
    pub days: u32,
    pub sunday_offset: u32,
    pub entries: Vec<CalendarEntry>,
    pub schedules: Vec<crate::PublicSchedule>,
}

// Same proleptic Gregorian calendar as the story clock, even for early era years.
fn first_weekday(year: u32, month: u32) -> u32 {
    let y = year - 1;
    let prior_days: u32 = (1..month).map(|m| month_days(year, m)).sum();
    (1 + y + y / 4 - y / 100 + y / 400 + prior_days) % 7
}

// Index existing saved scenes once on demand. New ones are indexed in the
// same transaction as their frame. A manual save may reattach an old scene.
fn index_missing(db: &Connection, book: &str) -> Result<()> {
    #[derive(Deserialize)]
    struct Frame {
        after: After,
    }
    #[derive(Deserialize)]
    struct After {
        timeline: Clock,
    }
    #[derive(Deserialize)]
    struct Clock {
        at: String,
    }
    let missing = db
        .prepare(
            "SELECT t.scene FROM turns t LEFT JOIN scene_times c ON c.scene=t.scene
         WHERE t.book=?1 AND c.scene IS NULL",
        )?
        .query_map([book], |r| r.get(0))?
        .collect::<rusqlite::Result<Vec<i64>>>()?;
    if missing.is_empty() {
        return Ok(());
    }
    let mut read = db.prepare("SELECT payload FROM frames WHERE scene=?1")?;
    let mut write = db.prepare("INSERT INTO scene_times(scene,at) VALUES(?1,?2)")?;
    for id in missing {
        let bytes: Vec<u8> = read.query_row([id], |row| row.get(0))?;
        let raw =
            miniz_oxide::inflate::decompress_to_vec(&bytes).map_err(|_| StoryError::Storage)?;
        let frame: Frame = serde_json::from_slice(&raw).map_err(|_| StoryError::Storage)?;
        write.execute(params![id, frame.after.timeline.at])?;
    }
    Ok(())
}

// Free text remains valid in the journal. Only an explicit year, month and
// day can be placed on the grid. Never resolve relative dates on each read.
fn deadline(value: &str, era: &str) -> Option<String> {
    let raw = value.trim();
    let raw = raw.strip_prefix(era).unwrap_or(raw).trim();
    let raw: String = raw
        .chars()
        .map(|c| match c {
            '０'..='９' => char::from(b'0' + (c as u32 - '０' as u32) as u8),
            '：' => ':',
            '／' => '/',
            _ => c,
        })
        .collect();
    let normalized = if raw.contains('年') {
        let (y, md) = raw.split_once('年')?;
        let (m, rest) = md.split_once('月')?;
        let (d, time) = rest.split_once('日')?;
        format!("{y}-{m}-{d} {time}")
    } else {
        raw.replace('/', "-")
    };
    let mut words = normalized.split_whitespace();
    let mut parts = words.next()?.split('-');
    let number = |v: &str| {
        v.bytes().all(|b| b.is_ascii_digit()).then_some(())?;
        v.parse::<u32>().ok()
    };
    let y = number(parts.next()?)?;
    let m = number(parts.next()?)?;
    let d = number(parts.next()?)?;
    if parts.next().is_some() {
        return None;
    }
    let day = format!("{y:04}-{m:02}-{d:02}");
    let Some(time) = words.next() else {
        return valid_time(&format!("{day} 00:00")).then_some(day);
    };
    if words.next().is_some() {
        return None;
    }
    let (h, min) = time.split_once(':')?;
    let at = format!("{day} {:02}:{:02}", number(h)?, number(min)?);
    valid_time(&at).then_some(at)
}

#[uniffi::export]
impl StoryStore {
    pub fn calendar_month(&self, revision: String, year: u32, month: u32) -> Result<StoryMonth> {
        if !(1..=9999).contains(&year) || !(1..=12).contains(&month) {
            return Err(StoryError::InvalidRecord);
        }
        self.current(&revision, |db, book| {
            let data: String =
                db.query_row("SELECT world FROM books WHERE id=?1", [book], |r| r.get(0))?;
            let world = World::decode(data).map_err(|_| StoryError::Storage)?;
            index_missing(db, book)?;
            let prefix = format!("{year:04}-{month:02}-");
            let mut query = db.prepare(
                "SELECT c.at,t.ordinal,s.recap FROM scene_times c
                 JOIN turns t ON t.scene=c.scene JOIN scenes s ON s.id=c.scene
                 WHERE t.book=?1 AND c.at>=?2 AND c.at<?3 ORDER BY c.at,t.ordinal",
            )?;
            let mut entries = query
                .query_map(params![book, prefix, format!("{prefix}32")], |r| {
                    Ok(CalendarEntry {
                        kind: CalendarKind::Scene,
                        at: r.get(0)?,
                        turn: Some(r.get(1)?),
                        title: r.get(2)?,
                        thread: None,
                    })
                })?
                .collect::<rusqlite::Result<Vec<_>>>()?;
            for (at, title) in agenda::known_events(db, book, &world)? {
                if at.starts_with(&prefix) {
                    entries.push(CalendarEntry {
                        kind: CalendarKind::Scheduled,
                        at,
                        title,
                        turn: None,
                        thread: None,
                    });
                }
            }
            let mut schedules = crate::attributes::recurring::visible(db, book, u32::MAX)?.upcoming;
            schedules.retain(|s| {
                s.page_id
                    .as_ref()
                    .is_none_or(|id| world.pages.iter().any(|p| &p.id == id))
            });
            for rule in &schedules {
                if rule.next.starts_with(&prefix) {
                    entries.push(CalendarEntry {
                        kind: CalendarKind::Scheduled,
                        at: rule.next.clone(),
                        turn: None,
                        thread: None,
                        title: format!("{}（{}）　{}", rule.name, rule.cycle, rule.detail),
                    });
                }
            }
            for rule in &world.timeline.rules {
                if rule.starts.starts_with(&prefix) {
                    entries.push(CalendarEntry {
                        kind: CalendarKind::Rule,
                        at: rule.starts.clone(),
                        title: format!("{}　{}", rule.topic, rule.next),
                        turn: None,
                        thread: None,
                    });
                }
            }
            let mut seen = HashSet::new();
            for step in StoryJournal::load(db, book)?.steps.into_iter().rev() {
                if seen.insert(step.thread.clone())
                    && step.status == JournalStatus::Open
                    && let Some(at) = deadline(&step.deadline, &world.timeline.era)
                    && at.starts_with(&prefix)
                {
                    entries.push(CalendarEntry {
                        kind: CalendarKind::Deadline,
                        at,
                        title: step.title,
                        turn: None,
                        thread: Some(step.thread),
                    });
                }
            }
            entries.sort_by(|a, b| a.at.cmp(&b.at));
            Ok(StoryMonth {
                days: month_days(year, month),
                sunday_offset: first_weekday(year, month),
                schedules,
                entries,
            })
        })
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn story_calendar_is_independent_of_device_time() {
        assert_eq!(first_weekday(1, 1), 1);
        assert_eq!(first_weekday(2000, 1), 6);
        assert_eq!(first_weekday(2024, 3), 5);
        assert_eq!(first_weekday(2025, 1), 3);
        assert_eq!(first_weekday(401, 1), 1);
        assert_eq!(
            deadline("星暦４２年３月２日９：３０", "星暦").as_deref(),
            Some("0042-03-02 09:30")
        );
        assert_eq!(deadline("42/3/2", "").as_deref(), Some("0042-03-02"));
        assert_eq!(deadline("42年3月2", ""), None);
        for v in [
            "次の満月",
            "4月3日",
            "42年2月29日",
            "星暦42年3月2日ごろ",
            "0042-04-31",
            "42-03-02 25:00",
        ] {
            assert_eq!(deadline(v, "星暦"), None);
        }
        assert_eq!(
            deadline("星暦42年3月2日", "星暦").as_deref(),
            Some("0042-03-02")
        );
        assert_eq!(
            deadline("0042-03-02 9:30", "").as_deref(),
            Some("0042-03-02 09:30")
        );
    }
}
