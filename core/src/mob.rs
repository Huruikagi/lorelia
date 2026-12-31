//! Ready-made portraits store style, body, clothing, accent, background and hair.
//! Human designs append a cheeks index.
//! Their positions and the catalogue order are part of the save format.
use super::{AvatarSlot, World};
use serde::{Deserialize, Serialize};
use std::collections::HashSet;

const COLORS: &[(&str, u32)] = &[
    ("若草", 0x92cb56),
    ("栗", 0x95533e),
    ("空", 0x51b9ee),
    ("紅", 0xe25550),
    ("紫", 0x8761c8),
    ("金", 0xffc343),
    ("象牙", 0xfff1d1),
    ("墨", 0x433a53),
    ("深緑", 0x265d59),
    ("砂", 0xffdfb3),
    ("紺", 0x33446d),
    ("葡萄", 0x813553),
    ("薄桃", 0xffdfce),
    ("褐色", 0xbf764d),
    ("銀", 0xc7cfe6),
    ("薄緑", 0xd4efd9),
    ("青磁", 0x39b29f),
    ("藤", 0xe3d8f7),
    ("橙", 0xec8134),
    ("桜", 0xffc6ce),
];

pub(crate) struct Design {
    name: &'static str,
    pub person: Option<usize>,
    pub outfit: u32,
    pub art: &'static str,
    colors: [u32; 5],
}

const fn person(
    name: &'static str,
    base: usize,
    outfit: u32,
    art: &'static str,
    colors: [u32; 5],
) -> Design {
    Design {
        name,
        person: Some(base),
        outfit,
        art,
        colors,
    }
}

const fn creature(name: &'static str, art: &'static str, colors: [u32; 5]) -> Design {
    Design {
        name,
        person: None,
        outfit: 0,
        art,
        colors,
    }
}

const DESIGNS: &[Design] = &[
    creature("ゴブリン", "goblin", [0, 1, 5, 8, 0]),
    creature("スライム", "slime", [2, 5, 4, 17, 0]),
    creature("スケルトン", "skull", [6, 4, 16, 10, 0]),
    creature("ドラゴン", "dragon", [3, 5, 0, 9, 0]),
    person("騎士", 3, 0, "knight", [9, 14, 3, 10, 1]),
    person("魔女", 2, 3, "witch", [12, 4, 5, 17, 7]),
    person("エルフ", 0, 1, "elf", [12, 8, 16, 15, 5]),
    person("少年", 1, 1, "", [9, 16, 1, 15, 18]),
    person("少女", 2, 2, "", [12, 3, 4, 19, 1]),
    person("旅人", 4, 3, "", [13, 10, 2, 9, 7]),
    person("行商人", 5, 2, "", [9, 5, 8, 17, 1]),
    person("宿屋の主人", 3, 3, "", [13, 11, 1, 9, 7]),
    person("長老", 7, 1, "", [9, 8, 4, 15, 6]),
    person("村人", 8, 2, "", [12, 16, 10, 19, 14]),
    creature("フード", "hood", [4, 10, 5, 17, 0]),
];

#[derive(Clone, Debug, PartialEq, Eq, Serialize, Deserialize, uniffi::Record)]
pub struct MobPortrait {
    pub name: String,
    #[serde(deserialize_with = "read_parts")]
    pub parts: Vec<u32>,
}

#[derive(uniffi::Record)]
pub struct MobStyle {
    pub name: String,
    pub parts: Vec<u32>,
    pub has_hair: bool,
}

fn preset(i: usize) -> Vec<u32> {
    let mut parts = vec![i as u32];
    parts.extend(DESIGNS[i].colors);
    add_default_cheeks(&mut parts);
    parts
}

pub(crate) fn add_default_cheeks(parts: &mut Vec<u32>) {
    if parts.len() == 6
        && let Some(style) = DESIGNS.get(parts[0] as usize)
        && style.person.is_some()
    {
        parts.push(if matches!(style.name, "少年" | "少女") {
            2
        } else {
            0
        });
    }
}

fn read_parts<'de, D: serde::Deserializer<'de>>(d: D) -> Result<Vec<u32>, D::Error> {
    let mut parts = Vec::<u32>::deserialize(d)?;
    add_default_cheeks(&mut parts);
    Ok(parts)
}

#[uniffi::export]
pub fn mob_styles() -> Vec<MobStyle> {
    DESIGNS
        .iter()
        .enumerate()
        .map(|(i, d)| MobStyle {
            name: d.name.into(),
            parts: preset(i),
            has_hair: d.person.is_some(),
        })
        .collect()
}

#[uniffi::export]
pub fn mob_palette() -> AvatarSlot {
    AvatarSlot {
        name: "配色".into(),
        labels: COLORS.iter().map(|(name, _)| name.to_string()).collect(),
        colors: COLORS.iter().map(|(_, rgb)| *rgb).collect(),
    }
}

pub(crate) fn names() -> String {
    DESIGNS
        .iter()
        .map(|d| d.name)
        .collect::<Vec<_>>()
        .join("、")
}

pub(crate) fn named(name: &str) -> Option<Vec<u32>> {
    DESIGNS.iter().position(|s| s.name == name).map(preset)
}

pub(crate) fn valid(p: &[u32]) -> bool {
    let Some(style) = p.first().and_then(|&i| DESIGNS.get(i as usize)) else {
        return false;
    };
    let shape = if style.person.is_some() {
        p.len() == 7 && p[6] <= 2
    } else {
        p.len() == 6
    };
    shape && p[1..6].iter().all(|&n| (n as usize) < COLORS.len())
}

pub(crate) fn design(p: &[u32]) -> Option<(&'static Design, [u32; 5])> {
    if !valid(p) {
        return None;
    }
    Some((
        &DESIGNS[p[0] as usize],
        std::array::from_fn(|i| COLORS[p[i + 1] as usize].1),
    ))
}

#[uniffi::export]
pub fn valid_mob_name(name: String) -> bool {
    !name.is_empty()
        && name.trim() == name
        && name.chars().count() <= 80
        && !name.contains(['「', '」', '\n', '\r', '[', ']'])
        && !name.ends_with([':', '：'])
}

pub(crate) fn valid_roster(mobs: &[MobPortrait]) -> bool {
    let mut names = HashSet::new();
    mobs.len() <= 256
        && mobs
            .iter()
            .all(|m| valid_mob_name(m.name.clone()) && names.insert(&m.name) && valid(&m.parts))
}

// Keep the parser shared by the reply importer and the reader. Do not infer speakers from prose.
#[uniffi::export]
pub fn speaker_label(line: String) -> Option<String> {
    let (prefix, speech) = line.trim().split_once('「')?;
    if speech
        .strip_suffix('」')?
        .contains(['「', '」', '\n', '\r'])
    {
        return None;
    }
    let prefix = prefix.trim();
    let name = prefix.strip_suffix([':', '：']).unwrap_or(prefix).trim();
    valid_mob_name(name.to_owned()).then(|| name.to_owned())
}

fn infer(name: &str) -> Option<Vec<u32>> {
    DESIGNS
        .iter()
        .position(|s| name.starts_with(s.name) || name.ends_with(s.name))
        .map(preset)
        .or_else(|| {
            let style = if name.contains("門番") || name.contains("兵士") || name.contains("衛兵")
            {
                "騎士"
            } else if name.contains("商人") {
                "行商人"
            } else if name.contains("老人") {
                "長老"
            } else if name.contains("人影") || name.contains("謎の声") {
                "フード"
            } else {
                return None;
            };
            named(style)
        })
}

// Allocate contrasting colours only when first meeting a speaker.
pub(crate) fn distinguish<'a>(
    mut parts: Vec<u32>,
    used: impl Iterator<Item = &'a Vec<u32>> + Clone,
) -> Vec<u32> {
    if !valid(&parts) {
        return parts;
    }
    let same = used.filter(|p| p.len() == parts.len() && p[0] == parts[0]);
    let taken = |n: u32| same.clone().any(|p| p[1] == n);
    if !taken(parts[1]) {
        return parts;
    }
    let variants = [
        [1, 7, 3, 9],
        [2, 4, 5, 10],
        [3, 5, 6, 11],
        [4, 16, 5, 15],
        [5, 3, 10, 8],
        [16, 10, 6, 19],
        [6, 4, 3, 7],
    ];
    if DESIGNS[parts[0] as usize].person.is_some() {
        for hair in [7, 5, 18, 14, 4, 1, 16, 3, 6] {
            if !same.clone().any(|p| p[5] == hair) {
                parts[5] = hair;
                parts[4] = (hair + 2) % COLORS.len() as u32;
                return parts;
            }
        }
    }
    if let Some(colors) = variants.into_iter().find(|v| !taken(v[0])) {
        parts[1..5].copy_from_slice(&colors);
    }
    parts
}

impl World {
    pub(crate) fn cast_mobs(&mut self, body: &str, hints: &serde_json::Value) {
        for name in body
            .lines()
            .filter_map(|line| speaker_label(line.to_string()))
        {
            if self.mobs.len() >= 256 {
                break;
            }
            if self.pages.iter().any(|p| p.title == name)
                || self.mobs.iter().any(|m| m.name == name)
            {
                continue;
            }
            let parts = hints
                .get(&name)
                .and_then(|v| v.as_str())
                .and_then(named)
                .or_else(|| infer(&name));
            if let Some(parts) = parts {
                let parts = distinguish(
                    parts,
                    self.mobs
                        .iter()
                        .map(|m| &m.parts)
                        .chain(self.pages.iter().map(|p| &p.avatar)),
                );
                self.mobs.push(MobPortrait { name, parts });
            }
        }
    }
}
