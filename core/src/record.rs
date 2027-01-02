use super::{Result, RuleChange, StoryError, WikiPage, WikiSection, World, world};
use serde::{Deserialize, Serialize};
use std::collections::HashSet;
use uuid::Uuid;

const MARKER: &str = "【記録】";
pub(crate) const RECORD_GUIDE: &str = r#"
場面中に時間を進めた場合、描写する各時点の規則を適用します。施行時刻より前はprevious、施行時刻以降はnext。同じ規則では施行済みのうち最新を使います。決まっただけでは先取りしません。
通常の返答は最初に本文を書き、その直後に必ず改行して次の形式の記録を1つだけ付けます。本文中に区切り記号を使いません。
【記録】
{"at":"0318-03-31 18:10","summary":"現在地・同行者・未解決の約束などを短くまとめた最新の状況","recap":"今回新たに起きた出来事。誰が誰に何を言い、何を決めたかを100字以内で記す","entries":[],"rules":[]}
atは今回の末尾での作中日時。summaryは未解決の事柄も引き継ぎます。notesは本人専用のメモです。発言・噂をどう扱うかは文脈を考慮し、ユーザーの入力と今回の描写で判明した場所、人物、関係、世界の前提を設定集へ反映します。
entriesには変化した見出しだけを {"page":"ページ名","category":"人物","heading":"人間関係","body":"その見出しの更新後の全文"} の形式で記録。既存の情報や[[リンク]]を失わず、該当するページや見出しがなければ新設できます。同名ページが複数あるときはidも指定。変更不要なら空配列。rulesは今回新たに決まった変更のみ。まだ施行されていない規則を現行の設定として書き換えません。どの形式例も作中の事実ではありません。
"#;

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
pub(crate) struct Entry {
    #[serde(default)]
    pub id: String,
    pub page: String,
    pub category: String,
    pub heading: String,
    pub body: String,
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct Changes {
    #[serde(default)]
    breakpoint: serde_json::Value,
    #[serde(default)]
    dreams: serde_json::Value,
    #[serde(default)]
    inventory: Vec<crate::inventory::Change>,
    #[serde(default)]
    attributes: Vec<crate::attributes::Operation>,
    #[serde(default)]
    recurring: Vec<crate::attributes::recurring::Edit>,
    #[serde(default)]
    conditions: crate::attributes::conditions::Patch,
    #[serde(default)]
    events: Vec<crate::agenda::Event>,
    #[serde(default)]
    cancel: Vec<u32>,
    #[serde(default)]
    happened: Vec<crate::agenda::Outcome>,
    #[serde(default)]
    away: Vec<crate::agenda::Activity>,
    #[serde(default)]
    returned: Vec<String>,
    #[serde(default)]
    interludes: serde_json::Value,
    #[serde(default)]
    pause: String,
    at: String,
    summary: String,
    #[serde(default)]
    recap: String,
    entries: Vec<Entry>,
    rules: Vec<RuleChange>,
    #[serde(default)]
    mobs: serde_json::Value,
    #[serde(default)]
    secrets: Vec<crate::secrets::Fact>,
    #[serde(default)]
    reveals: Vec<crate::secrets::Reveal>,
    #[serde(default)]
    knowledge: serde_json::Value,
    #[serde(default)]
    milestones: serde_json::Value,
}

#[derive(Debug, Clone, Serialize, Deserialize, uniffi::Record)]
pub struct SceneRecord {
    pub before: World,
    pub after: World,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub roll: Option<crate::DiceRoll>,
}

// Treat a standalone JSON object as metadata even if the model drops the marker.
fn object_start(text: &str) -> Option<usize> {
    let mut offset = 0;
    for line in text.split_inclusive('\n') {
        if line.trim_start().starts_with('{') {
            return Some(offset);
        }
        offset += line.len();
    }
    None
}

// Never show metadata or part of the separator while the reply is streaming.
#[uniffi::export]
pub fn visible_scene(text: String) -> String {
    let mut end = object_start(&text).unwrap_or(text.len());
    for marker in [MARKER, "【検索】", "【ダイス】", "【秘密】", "【非公開】"] {
        if let Some(i) = text.find(marker) {
            end = end.min(i);
        } else {
            for (n, _) in marker.char_indices().rev() {
                if text.ends_with(&marker[..n]) {
                    end = end.min(text.len() - n);
                    break;
                }
            }
        }
    }
    if end < text.len() {
        text[..end].trim_end().into()
    } else {
        text
    }
}

pub(crate) fn update_section(
    world: &mut World,
    entry: Entry,
    seen: &mut HashSet<(String, String)>,
    complete: &HashSet<(String, String)>,
) -> Result<()> {
    let title = entry.page.trim();
    let category = entry.category.trim();
    let heading = entry.heading.trim();
    if entry.body.trim().is_empty() || title.is_empty() || category.is_empty() {
        return Err(StoryError::InvalidRecord);
    }
    let mut candidates = world
        .pages
        .iter()
        .enumerate()
        .filter(|(_, p)| p.title == title && (entry.id.is_empty() || p.id == entry.id));
    let index = match candidates.next() {
        Some((index, page)) if page.category == category && candidates.next().is_none() => index,
        None if entry.id.is_empty() => {
            let id = Uuid::new_v4().to_string();
            world.pages.push(WikiPage {
                short_name: String::new(),
                photo: None,
                avatar: if category == super::PERSON {
                    world
                        .mobs
                        .iter()
                        .find(|m| m.name == title)
                        .map(|m| m.parts.clone())
                        .unwrap_or_else(|| super::default_avatar(id.clone()))
                } else {
                    vec![]
                },
                id,
                title: title.into(),
                category: category.into(),
                sections: vec![],
            });
            world.pages.len() - 1
        }
        _ => return Err(StoryError::InvalidRecord),
    };
    let page = &mut world.pages[index];
    let key = (page.id.clone(), heading.to_owned());
    let can_replace = complete.contains(&key);
    if !seen.insert(key) {
        return Err(StoryError::InvalidRecord);
    }
    let mut matching = page.sections.iter_mut().filter(|s| s.heading == heading);
    if let Some(section) = matching.next() {
        if matching.next().is_some() {
            return Err(StoryError::InvalidRecord);
        }
        if can_replace {
            section.body = entry.body;
            return Ok(());
        }
        // An excerpt (including a follow-up search result) never grants
        // permission to replace the unseen remainder of a section.
        let prefix: String = heading.chars().take(70).collect();
        let label = (1..=65)
            .map(|n| format!("{prefix}（追記{n}）"))
            .find(|name| !page.sections.iter().any(|s| s.heading == *name))
            .ok_or(StoryError::InvalidRecord)?;
        page.sections.push(WikiSection {
            heading: label,
            body: entry.body,
            links: vec![],
        });
    } else {
        page.sections.push(WikiSection {
            heading: heading.into(),
            body: entry.body,
            links: vec![],
        });
    }
    Ok(())
}

impl SceneRecord {
    pub(crate) fn decode(data: &[u8]) -> Result<Self> {
        let raw = miniz_oxide::inflate::decompress_to_vec(data).map_err(|_| StoryError::Storage)?;
        serde_json::from_slice(&raw).map_err(|_| StoryError::Storage)
    }

    pub(crate) fn from_response(
        before: &World,
        response: &str,
        complete: &HashSet<(String, String)>,
    ) -> Result<(String, Self, String, crate::people::SceneNotes)> {
        if response.trim().is_empty() {
            return Err(StoryError::Empty);
        }
        let (body, metadata) = response
            .split_once(MARKER)
            .ok_or(StoryError::InvalidRecord)?;
        let body = body.trim();
        if body.is_empty()
            || object_start(body).is_some()
            || body.starts_with("【確認】")
            || body.contains("【検索】")
            || body.contains("【ダイス】")
            || body.contains("【秘密】")
            || body.contains("【非公開】")
        {
            return Err(StoryError::InvalidRecord);
        }
        let json = world::json_body(metadata).map_err(|_| StoryError::InvalidRecord)?;
        let changes: Changes = serde_json::from_str(json).map_err(|_| StoryError::InvalidRecord)?;
        if changes.at.is_empty()
            || changes.at < before.timeline.at
            || changes.entries.len() > 64
            || changes.secrets.len() > 6
            || changes.summary.trim().is_empty()
        {
            return Err(StoryError::InvalidRecord);
        }
        let recap = if changes.recap.trim().is_empty() {
            changes.summary.trim()
        } else {
            changes.recap.trim()
        }
        .chars()
        .take(240)
        .collect();
        let mut after = before.clone();
        after.timeline.at = changes.at;
        after.timeline.summary = changes.summary;
        for rule in changes.rules {
            if !after.timeline.rules.contains(&rule) {
                after.timeline.rules.push(rule);
            }
        }
        after.cast_mobs(body, &changes.mobs);
        let mut seen = HashSet::new();
        for entry in changes.entries {
            update_section(&mut after, entry, &mut seen, complete)?;
        }
        // A new wiki page already carries the chosen icon. Keep pre-existing
        // assignments available if a page is removed or the turn is rewritten.
        after.mobs.retain(|m| {
            before.mobs.iter().any(|old| old.name == m.name)
                || !after
                    .pages
                    .iter()
                    .any(|page| page.title == m.name && page.category == super::PERSON)
        });
        after.bind_links();
        after.validate().map_err(|_| StoryError::InvalidRecord)?;
        Ok((
            body.to_owned(),
            Self {
                before: before.clone(),
                after,
                roll: None,
            },
            recap,
            crate::people::SceneNotes {
                breakpoint: changes.breakpoint.as_bool().unwrap_or(false),
                dreams: crate::people::items(&changes.dreams, 3).collect(),
                private_dreams: vec![],
                invalid_target: false,
                inventory: changes.inventory,
                attributes: changes.attributes,
                recurring: crate::attributes::recurring::Patch {
                    conditions: changes.conditions,
                    edits: changes.recurring,
                    paused: crate::people::valid(&changes.pause, 160)
                        && body.contains(&changes.pause),
                    ..Default::default()
                },
                agenda: crate::agenda::Patch {
                    events: changes.events,
                    cancel: changes.cancel,
                    happened: changes.happened,
                    away: changes.away,
                    returned: changes.returned,
                    interludes: changes.interludes,
                    pause: changes.pause,
                },
                secrets: crate::secrets::SecretPatch {
                    staged: vec![],
                    facts: changes.secrets,
                    reveals: changes.reveals,
                },
                knowledge: changes.knowledge,
                milestones: changes.milestones,
            },
        ))
    }

    // Replay the user's later edits on top of the pre-turn state. AI changes
    // are limited to the clock, summary, new rules, pages and section bodies.
    pub(crate) fn for_rewrite(&self, mut current: World) -> Result<World> {
        let before = &self.before;
        let after = &self.after;
        // Remove only untouched first appearances from the discarded reply.
        current
            .mobs
            .retain(|m| before.mobs.contains(m) || !after.mobs.contains(m));
        if current.timeline.at == after.timeline.at {
            current.timeline.at = before.timeline.at.clone();
        }
        if current.timeline.summary == after.timeline.summary {
            current.timeline.summary = before.timeline.summary.clone();
        }
        current
            .timeline
            .rules
            .retain(|r| !after.timeline.rules.contains(r) || before.timeline.rules.contains(r));
        // A later manual decision sets a lower bound on the restored clock.
        for rule in &current.timeline.rules {
            if rule.decided > current.timeline.at {
                current.timeline.at.clone_from(&rule.decided);
            }
        }
        current.pages.retain_mut(|page| {
            let Some(generated) = after.pages.iter().find(|p| p.id == page.id) else {
                return true;
            };
            let Some(old) = before.pages.iter().find(|p| p.id == page.id) else {
                // An explicit edit to an entirely new page adopts that page.
                return *page != *generated;
            };
            if old == generated {
                return true;
            }
            page.sections.retain_mut(|section| {
                if old.sections.contains(section) {
                    return true;
                }
                let Some(new) = generated.sections.iter().find(|s| *s == section) else {
                    return true;
                };
                if let Some(prior) = old.sections.iter().find(|s| s.heading == new.heading) {
                    *section = prior.clone();
                    true
                } else {
                    false
                }
            });
            // The user may have removed every original section.
            if page.sections.is_empty() {
                page.sections.push(WikiSection {
                    heading: "概要".into(),
                    body: String::new(),
                    links: vec![],
                });
            }
            true
        });
        current.bind_links();
        current.validate()?;
        Ok(current)
    }
}
