use super::{Result, StoryError, World};
use serde::{Deserialize, Serialize};
use std::collections::{HashMap, HashSet};

pub(crate) const MAX_WIKI_PAGES: usize = 256;

#[uniffi::export]
pub fn wiki_page_limit() -> u32 {
    MAX_WIKI_PAGES as u32
}

pub const PERSON: &str = "人物";

#[derive(Clone, Debug, PartialEq, Eq, Serialize, Deserialize, uniffi::Record)]
pub struct WikiPage {
    #[serde(default)]
    pub id: String,
    pub title: String,
    pub category: String,
    // Only a display caption. Title and id remain the keys for all story logic.
    #[serde(
        default,
        skip_serializing_if = "String::is_empty",
        deserialize_with = "caption"
    )]
    pub short_name: String,
    #[serde(
        default,
        skip_serializing_if = "Vec::is_empty",
        deserialize_with = "crate::avatar::deserialize"
    )]
    pub avatar: Vec<u32>,
    // The cropped image is stored once, never embedded in world or scene JSON.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub photo: Option<String>,
    pub sections: Vec<WikiSection>,
}

#[derive(Clone, Debug, PartialEq, Eq, Serialize, Deserialize, uniffi::Record)]
pub struct WikiSection {
    pub heading: String,
    pub body: String,
    #[serde(default, skip_serializing_if = "Vec::is_empty")]
    pub links: Vec<WikiLink>,
}

// One binding per label within a section. A nonempty target survives renames
// and deletions. Never redirect a dangling reference to a new namesake.
#[derive(Clone, Debug, PartialEq, Eq, Serialize, Deserialize, uniffi::Record)]
pub struct WikiLink {
    pub label: String,
    pub target: String,
}

#[derive(uniffi::Record)]
pub struct WikiTemplate {
    pub category: String,
    pub headings: Vec<String>,
}

#[uniffi::export]
pub fn wiki_templates() -> Vec<WikiTemplate> {
    [
        (
            PERSON,
            "基本情報 性別 年齢 容姿 性格 口調 来歴 能力 人間関係",
        ),
        ("場所", "所在地 景観 暮らし 通行規則 歴史"),
        ("国家", "領土 政治 文化 外交 沿革"),
        ("組織", "目的 拠点 構成員 規律 他組織との関係"),
        ("道具", "外見 用途 来歴 持ち主 使用条件"),
        ("魔法", "原理 習得方法 効果 代償 禁忌"),
        ("歴史・文化", "起源 年代 地域 風習 影響"),
    ]
    .into_iter()
    .map(|(category, headings)| WikiTemplate {
        category: category.into(),
        headings: headings.split_whitespace().map(String::from).collect(),
    })
    .collect()
}

fn valid(text: &str, max: usize) -> bool {
    !text.trim().is_empty() && text.chars().count() <= max
}

fn valid_id(id: &str) -> bool {
    !id.is_empty() && id.len() <= 64 && id.bytes().all(|c| c.is_ascii_alphanumeric() || c == b'-')
}

fn valid_caption(text: &str) -> bool {
    text.trim() == text
        && text.chars().count() <= 80
        && !text.chars().any(char::is_control)
        && !text.contains(['\u{2028}', '\u{2029}'])
}

// Treat a malformed optional model suggestion as an absent caption.
fn caption<'de, D: serde::Deserializer<'de>>(
    deserializer: D,
) -> std::result::Result<String, D::Error> {
    let value = serde_json::Value::deserialize(deserializer)?;
    Ok(value
        .as_str()
        .map(str::trim)
        .filter(|s| valid_caption(s))
        .unwrap_or_default()
        .to_owned())
}

impl WikiPage {
    pub(crate) fn validate(&self) -> Result<()> {
        if !valid_id(&self.id)
            || !valid(&self.title, 80)
            || self.title.contains(['[', ']', '\r', '\n'])
            || !valid(&self.category, 32)
            || (!self.short_name.is_empty()
                && (self.category != PERSON || !valid_caption(&self.short_name)))
            || (!self.avatar.is_empty()
                && (self.category != PERSON || !crate::avatar::valid(&self.avatar)))
            || self
                .photo
                .as_ref()
                .is_some_and(|id| self.category != PERSON || uuid::Uuid::try_parse(id).is_err())
            || self.sections.is_empty()
            || self.sections.len() > 64
        {
            return Err(StoryError::InvalidWorld);
        }
        for section in &self.sections {
            if !valid(&section.heading, 80)
                || section.body.chars().count() > 8000
                || section
                    .links
                    .iter()
                    .any(|link| !link.target.is_empty() && !valid_id(&link.target))
            {
                return Err(StoryError::InvalidWorld);
            }
        }
        Ok(())
    }
}

#[uniffi::export]
pub fn wiki_labels(body: String) -> Vec<String> {
    let mut seen = HashSet::new();
    body.split("[[")
        .skip(1)
        .filter_map(|part| part.split_once("]]").map(|(label, _)| label))
        .filter(|label| {
            valid(label, 80) && !label.contains(['[', ']', '\r', '\n']) && seen.insert(*label)
        })
        .map(String::from)
        .collect()
}

impl World {
    pub(crate) fn player_name(&self) -> Result<&str> {
        self.pages
            .iter()
            .find(|p| p.id == self.player && p.category == PERSON)
            .map(|p| p.title.as_str())
            .ok_or(StoryError::InvalidWorld)
    }

    pub(crate) fn validate(&self) -> Result<()> {
        if !valid(&self.title, 60)
            || !valid(&self.setting, 8000)
            || !valid(&self.situation, 4000)
            || self.notes.chars().count() > 4000
            || self.pages.len() > MAX_WIKI_PAGES
            || !super::mob::valid_roster(&self.mobs)
        {
            return Err(StoryError::InvalidWorld);
        }
        self.player_name()?;
        self.timeline.validate()?;
        let mut ids = HashSet::new();
        for page in &self.pages {
            page.validate()?;
            if !ids.insert(&page.id) {
                return Err(StoryError::InvalidWorld);
            }
        }
        Ok(())
    }

    pub(crate) fn bind_links(&mut self) {
        let mut titles = HashMap::new();
        for p in &self.pages {
            titles
                .entry(p.title.clone())
                .and_modify(|id: &mut String| id.clear())
                .or_insert_with(|| p.id.clone());
        }
        for section in self.pages.iter_mut().flat_map(|p| &mut p.sections) {
            let old: HashMap<_, _> = section
                .links
                .drain(..)
                .map(|l| (l.label, l.target))
                .collect();
            section.links = wiki_labels(section.body.clone())
                .into_iter()
                .map(|label| {
                    let target = old
                        .get(&label)
                        .filter(|s| !s.is_empty())
                        .or_else(|| titles.get(&label))
                        .cloned()
                        .unwrap_or_default();
                    WikiLink { label, target }
                })
                .collect();
        }
    }
}

#[uniffi::export]
pub fn bind_wiki(mut world: World) -> World {
    world.bind_links();
    world
}

#[uniffi::export]
pub fn valid_world(world: World) -> bool {
    world.validate().is_ok()
}

#[uniffi::export]
pub fn valid_page(page: WikiPage) -> bool {
    page.validate().is_ok()
}
