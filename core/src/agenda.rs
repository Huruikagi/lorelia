//! Private, path-local clock state. Only scenes that change it write a snapshot.
//! The next id survives an empty schedule. Elapsed time is never wall time.
use crate::{
    Result, StoryError, World,
    people::{person, valid},
    secrets::SecretPatch,
    valid_time,
};
use rusqlite::{Connection, OptionalExtension, params};
use serde::{Deserialize, Serialize};
use std::collections::HashSet;

pub(crate) const GUIDE: &str = r#"
語り手専用。必要な変化だけ【記録】のJSONに追加。以下は形式例。主人公が知る経緯のない出来事・予定・別行動を本文、確認、公開記録や設定集に漏らしません。
"events":[{"at":"0318-04-02 21:00","what":"追っ手が旧宿の扉を叩く","place":"旧宿","who":["人物id"]}]
日時の決まった一度きりの出来事だけを場面末より未来に予約。whatは120字、placeは40字、whoは関係者の人物idか名前を4人まで。場所・関係者は省略可。主人公に既知の予定はknown:trueを付ける。新規はidを省略。変更は既存の数値idを付け全項目を再指定、取消は "cancel":[2]。事情が変わった時だけ変更・取消。予約は最大12件。
"happened":[{"id":2,"hidden":"不在の旧宿を追っ手が捜索した"},{"id":1,"evidence":"扉が叩かれた","stop":true}]
毎回、休息・移動を含め末尾atまでに達する予約を時刻順に一度ずつ必ず処理。時刻前の発生や素通りは禁止。本人が対応すべき最初の場面で止め、stop:true、末尾atはその予定時刻。同時刻の分も処理。見届けてそのまま先に進める出来事だけstop:falseを明記。目にした出来事はevidenceに今回の本文を160字以内で直接引用。別の場所などで知らない結果は代わりにhiddenに120字以内で書く。自動で非公開記録に入るのでsecretsに重複登録せず、後で手紙や痕跡などから判明したらrevealsで明かす。
"away":[{"person":"人物id","goal":"港で聞き込み","place":"波止場","progress":"船員から荷主の名を聞いた"}],"returned":["合流した人物id"]
"interludes":[{"person":"合流した人物id","evidence":"リゼ「港で船員に会って、荷主の名前を聞いたよ」"}]
別行動を終えた本人が今回、期間中の行動や結果を主人公に具体的に報告したときだけ、returnedと一緒に幕間用のinterludesを付ける。evidenceは今回の本文から本人の名前で始まる報告の台詞か地の文をそのまま1行240字以内で引用。判明した場所・行動・結果を含め、挨拶だけ、単なる帰還、未公開の行動・経緯、嘘や憶測は対象外。幕間自体は書かない。
別行動する重要なNPCだけ最大8人。別れた時点と時間が大きく進む時・再登場時に必要な人だけ更新。goalは本人の目的80字、placeは現在地40字、progressは未公開の手がかり・進展を上書きで引き継ぎ160字まで（なければ空文字）。前回atから今回末までの経過だけ進める。直後は未達。本人の認識と移動・調査時間に従い、失敗、足止め、方針変更も扱う。確定した到着等はeventsに一度だけ予約しwhoに本人を含め、発生時に同じ結果をawayかreturnedに反映。再会、噂等で伝わった分だけ公開し、終了時はreturnedで外し、残る未公開の発見はsecretsに引き継ぐ。
"#;

#[derive(Default, Serialize, Deserialize)]
struct Agenda {
    next: u32,
    events: Vec<Event>,
    away: Vec<Activity>,
}

#[derive(Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
pub(crate) struct Event {
    #[serde(default)]
    id: u32,
    at: String,
    what: String,
    #[serde(default)]
    place: String,
    #[serde(default)]
    who: Vec<String>,
    #[serde(default)]
    known: bool,
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
pub(crate) struct Outcome {
    id: u32,
    #[serde(default)]
    evidence: String,
    #[serde(default)]
    hidden: String,
    #[serde(default)]
    stop: Option<bool>,
}

#[derive(Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
pub(crate) struct Activity {
    person: String,
    goal: String,
    place: String,
    #[serde(default)]
    progress: String,
    #[serde(default)]
    since: String,
    #[serde(default)]
    at: String,
}

impl Activity {
    fn start(&self) -> &str {
        if self.since.is_empty() {
            &self.at
        } else {
            &self.since
        }
    }
}

#[derive(Default)]
pub(crate) struct Patch {
    pub events: Vec<Event>,
    pub cancel: Vec<u32>,
    pub happened: Vec<Outcome>,
    pub away: Vec<Activity>,
    pub returned: Vec<String>,
    pub interludes: serde_json::Value,
    pub pause: String,
}

fn load(db: &Connection, book: &str, through: u32, world: &World) -> Result<Agenda> {
    let data: Option<String> = db
        .query_row(
            "SELECT a.data FROM turns t JOIN agendas a ON a.scene=t.scene
         WHERE t.book=?1 AND t.ordinal<=?2 ORDER BY t.ordinal DESC LIMIT 1",
            params![book, through],
            |row| row.get(0),
        )
        .optional()?;
    let Some(data) = data else {
        return Ok(Agenda::default());
    };
    let mut state: Agenda = serde_json::from_str(&data).map_err(|_| StoryError::Storage)?;
    state
        .away
        .retain(|a| person(world, &a.person) == Some(&a.person));
    Ok(state)
}

// Never send the private agenda, its ids, or its size to the calendar.
pub(crate) fn known_events(
    db: &Connection,
    book: &str,
    world: &World,
) -> Result<Vec<(String, String)>> {
    Ok(load(db, book, u32::MAX, world)?
        .events
        .into_iter()
        .filter(|event| event.known)
        .map(|event| (event.at, event.what))
        .collect())
}

pub(crate) fn context(
    db: &Connection,
    book: &str,
    through: u32,
    world: &World,
    focus: &mut String,
) -> Result<String> {
    let state = load(db, book, through, world)?;
    if state.events.is_empty() && state.away.is_empty() {
        return Ok(String::new());
    }
    let mut names = std::collections::BTreeMap::new();
    for id in state
        .away
        .iter()
        .map(|a| &a.person)
        .chain(state.events.iter().flat_map(|e| &e.who))
    {
        focus.push('\n');
        focus.push_str(id);
        if let Some(page) = world.pages.iter().find(|p| p.id == *id) {
            names.insert(id, &page.title);
            focus.push('\n');
            focus.push_str(&page.title);
        }
    }
    let data = serde_json::json!({"now":world.timeline.at,"events":state.events,"away":state.away,"names":names});
    Ok(format!(
        "\n語り手専用・未発生の予約（時刻順）と別行動。今回の末尾at以前の予約は必ずhappenedに含める。\n{data}"
    ))
}

impl Agenda {
    fn schedule(&mut self, world: &World, changes: Vec<Event>, cancel: Vec<u32>) -> Result<()> {
        let mut changed = HashSet::new();
        for id in cancel {
            let i = self
                .events
                .iter()
                .position(|e| e.id == id)
                .ok_or(StoryError::TimelineMismatch)?;
            self.events.remove(i);
        }
        let previous = self.next;
        for mut e in changes {
            if !valid_time(&e.at)
                || e.at <= world.timeline.at
                || !valid(&e.what, 120)
                || (!e.place.is_empty() && !valid(&e.place, 40))
                || e.who.len() > 4
            {
                return Err(StoryError::TimelineMismatch);
            }
            for who in &mut e.who {
                if !valid(who, 40) {
                    return Err(StoryError::TimelineMismatch);
                }
                if let Some(id) = person(world, who) {
                    *who = id.into();
                }
            }
            if e.id == 0 {
                self.next = self.next.checked_add(1).ok_or(StoryError::Storage)?;
                e.id = self.next;
                self.events.push(e);
            } else {
                if e.id > previous || !changed.insert(e.id) {
                    return Err(StoryError::TimelineMismatch);
                }
                let slot = self
                    .events
                    .iter_mut()
                    .find(|old| old.id == e.id)
                    .ok_or(StoryError::TimelineMismatch)?;
                *slot = e;
            }
        }
        self.events.sort_by(|a, b| a.at.cmp(&b.at));
        let mut unique = HashSet::new();
        if self.events.len() > 12
            || self
                .events
                .iter()
                .any(|e| !unique.insert((&e.at, &e.what, &e.place)))
        {
            return Err(StoryError::TimelineMismatch);
        }
        Ok(())
    }

    fn advance(
        &mut self,
        world: &World,
        updates: Vec<Activity>,
        returned: Vec<String>,
    ) -> HashSet<String> {
        let mut touched = HashSet::new();
        for key in returned {
            if let Some(id) = person(world, &key) {
                self.away.retain(|a| a.person != id);
                touched.insert(id.to_string());
            }
        }
        for mut update in updates {
            let Some(id) = person(world, &update.person) else {
                continue;
            };
            if !valid(&update.goal, 80)
                || !valid(&update.place, 40)
                || (!update.progress.is_empty() && !valid(&update.progress, 160))
                || !touched.insert(id.to_string())
            {
                continue;
            }
            if matches!(update.progress.as_str(), "なし" | "不明" | "未着手") {
                update.progress.clear();
            }
            update.person = id.into();
            update.at.clone_from(&world.timeline.at);
            // Always derive the period from the story clock, ignoring model timestamps.
            update.since.clone_from(&update.at);
            if let Some(old) = self.away.iter_mut().find(|a| a.person == update.person) {
                if update.at > old.at {
                    update.since = old.start().to_owned();
                    *old = update;
                }
            } else if self.away.len() < 8 {
                self.away.push(update);
            }
        }
        touched
    }

    fn resolve(
        &mut self,
        world: &World,
        outcomes: Vec<Outcome>,
        reply: &str,
        secrets: &mut SecretPatch,
        updated: &HashSet<String>,
    ) -> Result<()> {
        let n = self.events.partition_point(|e| e.at <= world.timeline.at);
        if n != outcomes.len() {
            return Err(StoryError::TimelineMismatch);
        }
        let mut due: Vec<_> = self.events.drain(..n).collect();
        for outcome in outcomes {
            let i = due
                .iter()
                .position(|e| e.id == outcome.id)
                .ok_or(StoryError::TimelineMismatch)?;
            if due[i].at != due[0].at {
                return Err(StoryError::TimelineMismatch);
            }
            let e = due.remove(i);
            if self
                .away
                .iter()
                .any(|a| e.who.contains(&a.person) && !updated.contains(&a.person))
            {
                return Err(StoryError::TimelineMismatch);
            }
            if outcome.hidden.is_empty() {
                if !valid(&outcome.evidence, 160)
                    || !reply.contains(&outcome.evidence)
                    || (outcome.stop != Some(false) && world.timeline.at != e.at)
                {
                    return Err(StoryError::TimelineMismatch);
                }
            } else {
                if outcome.stop == Some(true)
                    || !outcome.evidence.is_empty()
                    || !valid(&outcome.hidden, 120)
                {
                    return Err(StoryError::TimelineMismatch);
                }
                let mut tags: Vec<_> = e
                    .who
                    .into_iter()
                    .map(|id| {
                        world.pages.iter().find(|p| p.id == id).map_or(id, |p| {
                            p.title.chars().take(40).collect::<String>().trim().into()
                        })
                    })
                    .collect();
                if !e.place.is_empty() {
                    tags.push(e.place);
                }
                tags.push(e.at.clone());
                secrets.record_event(e.id, &e.at, outcome.hidden, tags);
            }
        }
        Ok(())
    }
}

impl Patch {
    pub fn check_target(
        &self,
        end: &crate::advance::AdvanceTarget,
        actual: &str,
        reply: &str,
    ) -> Result<()> {
        let paused = self.happened.iter().any(|e| e.stop == Some(true))
            || (valid(&self.pause, 160) && reply.contains(&self.pause));
        match end {
            crate::advance::AdvanceTarget::At(at)
                if actual == at || (actual < at.as_str() && paused) =>
            {
                Ok(())
            }
            crate::advance::AdvanceTarget::Event if paused => Ok(()),
            _ => Err(StoryError::TimelineMismatch),
        }
    }

    pub fn save(
        self,
        db: &Connection,
        book: &str,
        scene: i64,
        world: &World,
        public: [&str; 3],
        secrets: &mut SecretPatch,
    ) -> Result<Vec<String>> {
        // The old turn has already been detached on rewrite, and this scene
        // isn't in turns yet. Read exactly the predecessor path.
        let mut state = load(db, book, u32::MAX, world)?;
        let changed = !(self.events.is_empty()
            && self.cancel.is_empty()
            && self.happened.is_empty()
            && self.away.is_empty()
            && self.returned.is_empty());
        state.schedule(world, self.events, self.cancel)?;
        let hidden_events: Vec<_> = state
            .events
            .iter()
            .filter(|e| {
                !e.known
                    && self
                        .happened
                        .iter()
                        .any(|o| o.id == e.id && !o.hidden.is_empty())
            })
            .map(|e| e.what.clone())
            .collect();
        if let Some(reports) = self.interludes.as_array() {
            for report in reports.iter().take(8) {
                let Some(id) = report["person"].as_str().and_then(|key| person(world, key)) else {
                    continue;
                };
                if !self
                    .returned
                    .iter()
                    .any(|key| person(world, key) == Some(id))
                {
                    continue;
                }
                if let Some(activity) = state.away.iter().find(|a| a.person == id)
                    && let Some(evidence) = report["evidence"].as_str()
                {
                    crate::interlude::record(
                        db,
                        scene,
                        world,
                        id,
                        activity.start(),
                        public[0],
                        evidence,
                    )?;
                }
            }
        }
        let updated = state.advance(world, self.away, self.returned);
        state.resolve(world, self.happened, public[0], secrets, &updated)?;
        let private: Vec<_> = state
            .events
            .iter()
            .filter(|e| !e.known)
            .map(|e| e.what.clone())
            .chain(hidden_events)
            .chain(
                state
                    .away
                    .iter()
                    .filter(|a| !a.progress.is_empty())
                    .map(|a| a.progress.clone()),
            )
            .collect();
        if private
            .iter()
            .any(|s| public.iter().any(|text| text.contains(s)))
        {
            return Err(StoryError::TimelineMismatch);
        }
        if changed {
            let data = serde_json::to_string(&state).map_err(|_| StoryError::Storage)?;
            db.execute(
                "INSERT INTO agendas(scene,data) VALUES(?1,?2)",
                params![scene, data],
            )?;
        }
        Ok(private)
    }
}
