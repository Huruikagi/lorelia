//! Read only explicit public links and the same milestones used by SharedHistory.
//! There is no second graph to synchronize on edit, restore or regeneration.
use crate::{PERSON, Result, StoryStore, World};
use rusqlite::params;
use std::collections::{HashMap, HashSet};

pub(crate) const GUIDE: &str = r#"
人物相関図に載せる公に確定した関係は人物ページの「人間関係」に1行1件、片方のページだけに書きます。形式例は「→ [[相手のページ名]]：師として尊敬している」「↔ [[相手のページ名]]：幼なじみ」。→ はこのページの人物が相手に対して、← は相手がこの人物に対して、↔ は対等な関係です。説明は短く、リンクは行頭の相手1人だけ。主人公との関係も含め、主要人物同士の既知のつながりを優先します。同名で曖昧な相手、単なる言及、推測、未公開の血縁・内通やその存在は書きません。例は設定に含めません。
"#;

#[derive(Debug, PartialEq, Eq, uniffi::Record)]
pub struct PersonRelation {
    pub source: String,
    pub target: String,
    pub mutual: bool,
    pub label: String,
}

fn parse_line(line: &str) -> Option<(char, &str, &str)> {
    let line = line.trim();
    let arrow = line.chars().next()?;
    if !matches!(arrow, '→' | '←' | '↔') {
        return None;
    }
    let (name, rest) = line[arrow.len_utf8()..]
        .trim_start()
        .strip_prefix("[[")?
        .split_once("]]")?;
    let label = rest.trim_start().strip_prefix(['：', ':'])?.trim();
    if label.is_empty() || label.contains("[[") || label.contains("]]") {
        return None;
    }
    Some((arrow, name, label))
}

#[uniffi::export]
pub fn person_relations(world: World) -> Vec<PersonRelation> {
    let people: HashSet<_> = world
        .pages
        .iter()
        .filter(|p| p.category == PERSON)
        .map(|p| p.id.as_str())
        .collect();
    let mut seen = HashSet::new();
    let mut result = vec![];
    for page in world.pages.iter().filter(|p| p.category == PERSON) {
        for section in &page.sections {
            let heading = section.heading.trim();
            if heading != "人間関係" && !heading.starts_with("人間関係（追記") {
                continue;
            }
            // A binding is authoritative, even if a namesake now exists.
            let links: HashMap<_, _> = section
                .links
                .iter()
                .map(|link| (link.label.as_str(), link.target.as_str()))
                .collect();
            for line in section.body.lines() {
                let Some((arrow, name, label)) = parse_line(line) else {
                    continue;
                };
                let Some(&other) = links.get(name) else {
                    continue;
                };
                if other == page.id || !people.contains(other) {
                    continue;
                }
                let (mut source, mut target) = (page.id.as_str(), other);
                let mutual = arrow == '↔';
                if arrow == '←' || (mutual && source > target) {
                    std::mem::swap(&mut source, &mut target);
                }
                if seen.insert((source, target, mutual, label)) {
                    result.push(PersonRelation {
                        source: source.into(),
                        target: target.into(),
                        mutual,
                        label: label.into(),
                    });
                }
            }
        }
    }
    result
}

#[derive(Debug, PartialEq, Eq, uniffi::Record)]
pub struct PublicBond {
    pub person: String,
    pub relation: String,
    pub turn: u32,
}

#[uniffi::export]
impl StoryStore {
    // One row per person even on long paths. Load full history on demand only.
    pub fn public_bonds(
        &self,
        revision: String,
        player: String,
        through: u32,
    ) -> Result<Vec<PublicBond>> {
        self.current(&revision, |db, book| {
            let mut q = db.prepare(
                "SELECT person,relation,ordinal FROM (
                    SELECT m.person,m.relation,t.ordinal,
                    row_number() OVER (PARTITION BY m.person ORDER BY t.ordinal DESC) AS n
                    FROM milestones m JOIN turns t ON t.scene=m.scene
                    WHERE t.book=?1 AND t.ordinal<=?2 AND m.player=?3
                 ) WHERE n=1 ORDER BY ordinal DESC,person",
            )?;
            Ok(q.query_map(params![book, through, player], |r| {
                Ok(PublicBond {
                    person: r.get(0)?,
                    relation: r.get(1)?,
                    turn: r.get(2)?,
                })
            })?
            .collect::<rusqlite::Result<_>>()?)
        })
    }
}
