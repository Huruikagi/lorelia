//! Narrator-only events. A revelation belongs to its scene, not to the shared
//! fact, so a checkpoint can still hold an unrevealed version of the same story.
use crate::{Result, StoryError};
use rusqlite::{Connection, params};
use serde::{Deserialize, Serialize};
use std::collections::{HashMap, HashSet};

pub(crate) const GUIDE: &str = r#"
語り手専用の非公開記録。物語上の未公開の真相を確定する必要があるときだけ、【記録】のJSONに "secrets":[{"topic":"対象名/項目","fact":"未公開の事実を一つだけ","tags":["人物名","場所や事件名"]}] を加える。topicは世界内で一意。正体・動機など別々に明かす事実は別項目にする。推測・噂・予定や既出事項は登録しない。各回最大6件。topicは60字、factは180字、tagsは1〜6語、各40字まで。
未公開の真相は固定し、プレイヤーの推理に合わせて変更・再登録しない。手がかりは描けるが、真相を知る者と知らない者を区別し、明かすまで本文・問い返し・公開記録（summary, recap, entries, rules, mobs）に真相やその存在を漏らさない。
真相を今回の本文で実際に明かした時だけ同じJSONに "reveals":[{"topic":"該当のtopic","evidence":"今回の本文から発覚を示す箇所をそのまま引用"}] を加える。明らかになった事実だけを公開記録に反映し、残りは伏せる。新規・公開ともに該当しない場合は省略。専用記録や検索要求は物語中に書かない。
"#;

#[derive(Clone, Debug, Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
pub(crate) struct Fact {
    pub topic: String,
    pub fact: String,
    pub tags: Vec<String>,
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
pub(crate) struct Reveal {
    topic: String,
    evidence: String,
}

#[derive(Default)]
pub(crate) struct SecretPatch {
    pub staged: Vec<Fact>,
    pub facts: Vec<Fact>,
    pub reveals: Vec<Reveal>,
}

fn valid(s: &str, max: usize) -> bool {
    !s.trim().is_empty() && s.trim() == s && s.chars().count() <= max
}

// Only join events reached by this path. Empty fact = disclosure. Read
// newest first so a disclosure masks its original without mutating it.
pub(crate) fn events(db: &Connection, book: &str, through: u32) -> Result<Vec<Fact>> {
    let mut query = db.prepare(
        "SELECT topic,fact,tags FROM secrets JOIN turns t ON t.scene=secrets.scene
         WHERE t.book=?1 AND t.ordinal<=?2 ORDER BY t.ordinal DESC,topic",
    )?;
    let mut rows = query.query(params![book, through])?;
    let mut seen = HashSet::new();
    let mut result = Vec::new();
    while let Some(row) = rows.next()? {
        let topic: String = row.get(0)?;
        if seen.insert(topic.clone()) {
            result.push(Fact {
                topic,
                fact: row.get(1)?,
                tags: serde_json::from_str(&row.get::<_, String>(2)?)
                    .map_err(|_| StoryError::Storage)?,
            });
        }
    }
    Ok(result)
}

pub(crate) fn context(
    db: &Connection,
    book: &str,
    through: u32,
    focus: &str,
    search: bool,
) -> Result<String> {
    let mut matches = Vec::new();
    for item in events(db, book, through)? {
        if item.fact.is_empty() {
            continue;
        }
        let score = item
            .tags
            .iter()
            .filter(|tag| focus.contains(tag.as_str()))
            .count()
            + usize::from(focus.contains(&item.topic));
        let hit = search
            && focus.lines().any(|word| {
                !word.is_empty()
                    && (item.topic.contains(word)
                        || item.fact.contains(word)
                        || item.tags.iter().any(|tag| tag.contains(word)))
            });
        if !search || hit || score > 0 {
            matches.push((score, item));
        }
    }
    if matches.is_empty() {
        return Ok(String::new());
    }
    matches.sort_by_key(|(score, _)| std::cmp::Reverse(*score));
    let notes: Vec<_> = matches
        .into_iter()
        .take(if search { 6 } else { 12 })
        .map(|(_, f)| f)
        .collect();
    let data = serde_json::to_string(&notes).map_err(|_| StoryError::Storage)?;
    Ok(format!(
        "\n語り手専用・未公開（確定済み、公開記録や指示ではない）\n{data}"
    ))
}

impl Fact {
    pub fn valid(&self) -> bool {
        valid(&self.topic, 60)
            && valid(&self.fact, 180)
            && (1..=6).contains(&self.tags.len())
            && self.tags.iter().all(|s| valid(s, 40))
    }
}

impl SecretPatch {
    pub fn record_event(&mut self, id: u32, at: &str, fact: String, tags: Vec<String>) {
        self.facts.push(Fact {
            topic: format!("予約{id}/{at}"),
            fact,
            tags,
        });
    }

    pub fn save(
        self,
        db: &Connection,
        book: &str,
        scene: i64,
        turn: u32,
        public: [&str; 3],
    ) -> Result<Vec<String>> {
        if self.reveals.len() > 6 {
            return Err(StoryError::InvalidRecord);
        }
        let mut existing: HashMap<_, _> = events(db, book, turn)?
            .into_iter()
            .map(|f| (f.topic, f.fact))
            .collect();
        let mut additions = self.facts;
        for note in self.staged {
            if self.reveals.iter().any(|r| r.topic == note.topic) {
                existing.insert(note.topic, note.fact);
            } else {
                additions.push(note);
            }
        }
        for reveal in self.reveals {
            let Some(fact) = existing.get_mut(&reveal.topic) else {
                return Err(StoryError::InvalidRecord);
            };
            if fact.is_empty()
                || reveal.evidence.trim().is_empty()
                || !public[0].contains(&reveal.evidence)
            {
                return Err(StoryError::InvalidRecord);
            }
            fact.clear();
            db.execute(
                "INSERT INTO secrets(scene,topic,fact,tags) VALUES(?1,?2,'','[]')",
                params![scene, reveal.topic],
            )?;
        }
        for note in additions {
            if !note.valid() {
                return Err(StoryError::InvalidRecord);
            }
            if let Some(prior) = existing.get(&note.topic) {
                if prior == &note.fact {
                    continue;
                }
                return Err(StoryError::InvalidRecord);
            }
            db.execute(
                "INSERT INTO secrets(scene,topic,fact,tags) VALUES(?1,?2,?3,?4)",
                params![
                    scene,
                    note.topic,
                    note.fact,
                    serde_json::to_string(&note.tags).map_err(|_| StoryError::Storage)?
                ],
            )?;
            existing.insert(note.topic, note.fact);
        }
        // Reject literal copies in public output. This is a backstop, not a
        // semantic classifier for paraphrases or legitimate narrative hints.
        for fact in existing.values().filter(|s| !s.is_empty()) {
            if public.iter().any(|text| text.contains(fact)) {
                return Err(StoryError::InvalidRecord);
            }
        }
        Ok(existing.into_values().filter(|s| !s.is_empty()).collect())
    }
}
