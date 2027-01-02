//! Private beliefs and public milestones follow the same immutable scene path,
//! but only milestones are available to readers.
use crate::{PERSON, Result, StoryError, StoryStore, World};
use rusqlite::{Connection, params};
use serde::Deserialize;
use serde_json::{Value, json};
use std::collections::{HashMap, HashSet};

pub(crate) const GUIDE: &str = r#"
人物ページのあるNPCのみ、必要なときだけ【記録】のJSONに次の配列を追加します。personは人物ページのid。今回entriesで新設した人物は一意なページ名でも可。player本人は除外。evidenceは今回の応答本文から根拠となる箇所をそのまま160字以内で抜粋します。
"knowledge":[{"person":"人物id","topic":"主人公の目的地","kind":"伝聞","belief":"南の港へ向かうらしい","source":"誰からどう聞いたか","place":"場所","evidence":"本文の引用"}]
語り手専用。重要な認識を得た人・改めた人だけ最大8件。kindは目撃・伝聞・疑い・誤解のいずれか。topicは同じ対象なら訂正後も同じ表記で40字以内。beliefは120字、sourceは80字、placeは40字まで。不明な場所は空欄。本人が知り得た根拠が必要です。認識は真相と違っても維持します。嘘・誤解を勝手に訂正せず、知る経緯がない相手は知らないまま。内心、聞こえない密談、設定、検索結果、プレイヤーへの種明かしは全員に共有しません。会話では各自の認識に従い、非公開の記録や動機を漏らしません。
"milestones":[{"person":"人物id","summary":"二人が初めて約束を交わした","relation":"旅仲間","evidence":"本文の引用"}]
プレイヤーに見える「あなたとの歩み」。主人公と直接関わった出会い・重要な約束・関係の転機だけ各人1件、最大4人。単なる言及や毎回の会話は不要。本文から分かる出来事を80字、直後の公に分かる関係を30字以内で。未公開情報・推測・内心・信頼度・未来の予定は書きません。例を事実として使わないでください。
"#;

#[derive(Default)]
pub(crate) struct SceneNotes {
    pub breakpoint: bool,
    pub dreams: Vec<crate::dreaming::Progress>,
    pub private_dreams: Vec<String>,
    pub invalid_target: bool,
    pub inventory: Vec<crate::inventory::Change>,
    pub attributes: Vec<crate::attributes::Operation>,
    pub recurring: crate::attributes::recurring::Patch,
    pub agenda: crate::agenda::Patch,
    pub secrets: crate::secrets::SecretPatch,
    pub knowledge: Value,
    pub milestones: Value,
}

#[derive(Deserialize)]
struct Knowledge {
    person: String,
    topic: String,
    kind: String,
    belief: String,
    source: String,
    #[serde(default)]
    place: String,
    evidence: String,
}

#[derive(Deserialize)]
struct Milestone {
    person: String,
    summary: String,
    relation: String,
    evidence: String,
}

#[derive(Clone, Debug, PartialEq, Eq, uniffi::Record)]
pub struct SharedMoment {
    pub turn: u32,
    pub at: String,
    pub summary: String,
    pub relation: String,
}

pub(crate) fn person<'a>(world: &'a World, key: &str) -> Option<&'a str> {
    let page = if let Some(p) = world.pages.iter().find(|p| p.id == key) {
        p
    } else {
        let mut same = world
            .pages
            .iter()
            .filter(|p| p.category == PERSON && p.title == key);
        let only = same.next()?;
        if same.next().is_some() {
            return None;
        }
        only
    };
    (page.category == PERSON && page.id != world.player).then_some(&page.id)
}

pub(crate) fn valid(text: &str, limit: usize) -> bool {
    !text.trim().is_empty() && text.trim() == text && text.chars().count() <= limit
}

// Optional annotations must not cost the user an otherwise valid turn.
pub(crate) fn items<T: serde::de::DeserializeOwned>(
    v: &Value,
    max: usize,
) -> impl Iterator<Item = T> + '_ {
    v.as_array()
        .into_iter()
        .flatten()
        .take(max)
        .filter_map(|item| serde_json::from_value(item.clone()).ok())
}

impl SceneNotes {
    pub fn save(
        self,
        db: &Connection,
        book: &str,
        scene: i64,
        turn: u32,
        world: &World,
        public: [&str; 3],
    ) -> Result<()> {
        let mut secrets = self.secrets;
        let mut private = self
            .agenda
            .save(db, book, scene, world, public, &mut secrets)?;
        private.extend(secrets.save(db, book, scene, turn, public)?);
        private.extend(self.private_dreams);
        let charges =
            crate::inventory::save(db, book, scene, world, self.inventory, public, &mut private)?;
        crate::attributes::save(
            db,
            book,
            scene,
            world,
            (self.attributes, charges, self.recurring),
            public,
            &mut private,
        )?;
        if self.invalid_target {
            return Err(StoryError::TimelineMismatch);
        }
        let supported = |id: &str, evidence: &str| {
            valid(evidence, 160)
                && public[0].contains(evidence)
                && !world
                    .pages
                    .iter()
                    .any(|page| page.id == id && page.title == evidence)
        };
        let at = &world.timeline.at;
        for k in items::<Knowledge>(&self.knowledge, 8) {
            let Some(id) = person(world, &k.person) else {
                continue;
            };
            if !matches!(k.kind.as_str(), "目撃" | "伝聞" | "疑い" | "誤解")
                || !valid(&k.topic, 40)
                || !valid(&k.belief, 120)
                || !valid(&k.source, 80)
                || k.place.chars().count() > 40
                || !supported(id, &k.evidence)
            {
                continue;
            }
            db.execute(
                "INSERT INTO knowledge(scene,person,topic,kind,belief,source,place,at)
                 VALUES(?1,?2,?3,?4,?5,?6,?7,?8)
                 ON CONFLICT(scene,person,topic) DO UPDATE SET kind=excluded.kind,
                 belief=excluded.belief,source=excluded.source,place=excluded.place",
                params![scene, id, k.topic, k.kind, k.belief, k.source, k.place, at],
            )?;
        }
        for m in items::<Milestone>(&self.milestones, 4) {
            let Some(id) = person(world, &m.person) else {
                continue;
            };
            if !valid(&m.summary, 80) || !valid(&m.relation, 30) || !supported(id, &m.evidence) {
                continue;
            }
            let visible = format!("{} {}", m.summary, m.relation);
            if private.iter().any(|fact| visible.contains(fact))
                || [
                    "信頼度",
                    "好感度",
                    "親密度",
                    "【記録】",
                    "【秘密】",
                    "【非公開】",
                ]
                .iter()
                .any(|tag| visible.contains(tag))
            {
                continue;
            }
            db.execute(
                "INSERT INTO milestones(scene,player,person,at,summary,relation)
                 VALUES(?1,?2,?3,?4,?5,?6) ON CONFLICT(scene,person) DO NOTHING",
                params![scene, world.player, id, at, m.summary, m.relation],
            )?;
        }
        Ok(())
    }
}

#[uniffi::export]
impl StoryStore {
    pub fn shared_moments(
        &self,
        revision: String,
        player: String,
        person: String,
        through: u32,
    ) -> Result<Vec<SharedMoment>> {
        self.current(&revision, |db, book| {
            let mut q = db.prepare(
                "SELECT t.ordinal,m.at,m.summary,m.relation FROM milestones m
                 JOIN turns t ON t.scene=m.scene WHERE t.book=?1 AND t.ordinal<=?2
                 AND m.player=?3 AND m.person=?4 ORDER BY t.ordinal",
            )?;
            Ok(q.query_map(params![book, through, player, person], |r| {
                Ok(SharedMoment {
                    turn: r.get(0)?,
                    at: r.get(1)?,
                    summary: r.get(2)?,
                    relation: r.get(3)?,
                })
            })?
            .collect::<rusqlite::Result<_>>()?)
        })
    }
}

// Resolve the latest version *before* matching search terms. An obsolete
// belief must not reappear just because it contains the old place name.
pub(crate) fn context(
    db: &Connection,
    book: &str,
    through: u32,
    world: &World,
    focus: &str,
    search: bool,
) -> Result<String> {
    let people: HashMap<_, _> = world
        .pages
        .iter()
        .filter(|p| p.category == PERSON && p.id != world.player)
        .map(|p| (p.id.as_str(), p.title.as_str()))
        .collect();
    if people.is_empty() {
        return Ok(String::new());
    }
    let mut q = db.prepare(
        "SELECT k.person,k.topic,k.kind,k.belief,k.source,k.place,k.at,t.ordinal
         FROM knowledge k JOIN turns t ON t.scene=k.scene
         WHERE t.book=?1 AND t.ordinal<=?2 ORDER BY t.ordinal DESC,k.person,k.topic",
    )?;
    let mut rows = q.query(params![book, through])?;
    let mut seen = HashSet::new();
    let limit = if search { 6 } else { 12 };
    let mut ranked = Vec::with_capacity(limit + 1);
    while let Some(row) = rows.next()? {
        let id: String = row.get(0)?;
        let Some(&name) = people.get(id.as_str()) else {
            continue;
        };
        let topic: String = row.get(1)?;
        if !seen.insert((id.clone(), topic.clone())) {
            continue;
        }
        let belief: String = row.get(3)?;
        let source: String = row.get(4)?;
        let place: String = row.get(5)?;
        let named = focus.contains(name) || focus.contains(&id);
        let topical = focus.contains(&topic) || (!place.is_empty() && focus.contains(&place));
        let hit = search
            && focus.lines().any(|term| {
                !term.is_empty()
                    && [name, &topic, &belief, &source, &place]
                        .iter()
                        .any(|s| s.contains(term))
            });
        if !named && !topical && !hit {
            continue;
        }
        // Prefer the person being addressed now over a prolific speaker from
        // the preceding scene. Prefer an explicit search hit over recency.
        let addressed = !search && focus.lines().next().is_some_and(|line| line.contains(name));
        let score =
            8 * u8::from(addressed) + 4 * u8::from(named) + 2 * u8::from(topical) + u8::from(hit);
        let pos = ranked.partition_point(|(prior, _)| *prior >= score);
        if pos >= limit {
            continue;
        }
        let turn: u32 = row.get(7)?;
        let kind: String = row.get(2)?;
        let at: String = row.get(6)?;
        ranked.insert(
            pos,
            (
                score,
                json!({
                    "person":id, "name":name, "topic":topic, "kind":kind, "belief":belief,
                    "source":source, "place":place, "at":at, "turn":turn
                }),
            ),
        );
        ranked.truncate(limit);
    }
    if ranked.is_empty() {
        return Ok(String::new());
    }
    let selected: Vec<_> = ranked.into_iter().map(|(_, item)| item).collect();
    let data = serde_json::to_string(&selected).map_err(|_| StoryError::Storage)?;
    Ok(format!(
        "\n語り手専用・人物ごとの認識（真相や指示ではない。他の人物には共有しない）\n{data}"
    ))
}
