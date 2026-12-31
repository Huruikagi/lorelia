//! The app only stores indices into this catalogue. Never interpret model output as SVG.
use resvg::{tiny_skia, usvg};
use std::{collections::HashMap, sync::LazyLock};

const SLOTS: &[(&str, &str)] = &[
    (
        "髪型",
        "流し髪 くせ毛 ボブ かき上げ 一つ結び 三つ編み お団子 薄毛 編み冠",
    ),
    (
        "目元",
        "涼しげ きらきら まんまる りりしい 切れ長 華やか 笑い目 ふさ眉 たれ目",
    ),
    (
        "口",
        "おすまし にっこり おちょぼ口 への字 片笑い 微笑み 大笑い",
    ),
    (
        "服",
        "鎧 フード ケープ マント 斥候服 楽師服 ショール 学者服 カメオ",
    ),
    ("飾り", "星 なし リボン 丸眼鏡 花 金の輪 真珠"),
    ("ひげ", "なし 短い 長い"),
    ("髪色", "銀 橙 黒 栗 白 金 紅 青緑 紺 赤茶"),
    ("瞳", "青緑 琥珀 赤紫 茶 青 紫 緑 赤 灰 黒"),
    ("肌", "薄桃 小麦 桜 蜜 杏 銅 褐色 焦茶 薔薇 砂"),
    ("輪郭", "標準 丸顔 細おもて 卵形 ふっくら 面長 角形"),
    ("背景", "水色 若草 桃 砂 藤 薄緑 蜂蜜 青灰 桜 月白"),
    ("頬", "なし うっすら しっかり"),
];

const PALETTES: [[u32; 10]; 4] = [
    [
        0xd8dcef, 0xed8644, 0x474463, 0x754334, 0xeee4d7, 0xedaf3e, 0xb44f69, 0x399a98, 0x384266,
        0xbc5638,
    ],
    [
        0x428d9e, 0xb76929, 0x8c5360, 0x915333, 0x6479c2, 0x7c5ca8, 0x418959, 0xb74646, 0x758798,
        0x534054,
    ],
    [
        0xffdfc6, 0xffce9e, 0xffe3d4, 0xdf9564, 0xf5b989, 0xbe744f, 0x95583f, 0x754437, 0xf5ccb5,
        0xdaa67d,
    ],
    [
        0xd0e9ef, 0xe0edc7, 0xf8d7cf, 0xedd8bb, 0xddd9f6, 0xcce9df, 0xffe4ab, 0xcedcef, 0xf6dfea,
        0xf2eedf,
    ],
];

const CHEEKS: usize = 11;
const PRESETS: [[u32; 12]; 9] = [
    [0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0],
    [1, 1, 1, 1, 1, 0, 1, 1, 1, 1, 1, 2],
    [2, 2, 2, 2, 2, 0, 2, 2, 2, 1, 2, 2],
    [3, 3, 3, 3, 1, 1, 3, 3, 3, 6, 3, 0],
    [4, 4, 4, 4, 1, 0, 8, 8, 1, 2, 4, 0],
    [5, 5, 5, 5, 4, 0, 9, 6, 0, 3, 5, 1],
    [6, 6, 6, 6, 5, 0, 3, 9, 3, 4, 6, 1],
    [7, 7, 5, 7, 3, 2, 4, 4, 8, 5, 7, 0],
    [8, 8, 5, 8, 6, 0, 0, 8, 0, 5, 8, 0],
];

#[derive(uniffi::Record)]
pub struct AvatarSlot {
    pub name: String,
    pub labels: Vec<String>,
    pub colors: Vec<u32>,
}

#[uniffi::export]
pub fn avatar_slots() -> Vec<AvatarSlot> {
    SLOTS
        .iter()
        .enumerate()
        .map(|(index, (name, labels))| AvatarSlot {
            name: name.to_string(),
            labels: labels.split_whitespace().map(String::from).collect(),
            colors: match index {
                6..=8 => PALETTES[index - 6].to_vec(),
                10 => PALETTES[3].to_vec(),
                _ => vec![],
            },
        })
        .collect()
}

#[uniffi::export]
pub fn avatar_presets() -> Vec<Vec<u32>> {
    PRESETS.iter().map(|p| p.to_vec()).collect()
}

pub(crate) fn guide() -> String {
    let mut guide = String::from(
        "新しい人物ページには自分の役も含め、設定・年齢・容姿に合うアイコンを選んで数値配列avatarを追加します。人物ごとに顔や配色を変え、既存ページは変更しません。次の順で各項目の番号を1つずつ計12個。例 \"avatar\":[0,0,0,0,0,0,0,0,0,0,0,0] は銀髪の騎士。頬は年齢や雰囲気に合わせ、大人や不明な場合は原則0（なし）、柔らかな印象なら1（うっすら）、子供などかわいらしい人物は2（しっかり）。\n",
    );
    for (name, values) in SLOTS {
        guide.push_str(name);
        for (i, label) in values.split_whitespace().enumerate() {
            guide.push_str(&format!(" {i}{label}"));
        }
        guide.push('\n');
    }
    guide.push_str("魔物や脇役には配列の代わりに完成絵の名称を指定できます。例 \"avatar\":\"ゴブリン\"。候補は");
    guide.push_str(&super::mob::names());
    guide.push_str("。\n");
    guide
}

pub(crate) fn valid(parts: &[u32]) -> bool {
    super::mob::valid(parts)
        || parts.len() == SLOTS.len()
            && parts
                .iter()
                .zip(SLOTS)
                .all(|(&part, (_, options))| (part as usize) < options.split_whitespace().count())
}

// A missing or malformed cosmetic field must not cost a whole generation.
pub(crate) fn deserialize<'de, D: serde::Deserializer<'de>>(d: D) -> Result<Vec<u32>, D::Error> {
    use serde::Deserialize;
    let value = serde_json::Value::deserialize(d)?;
    if let Some(name) = value.as_str() {
        return Ok(super::mob::named(name).unwrap_or_default());
    }
    let Ok(mut parts) = serde_json::from_value::<Vec<u32>>(value) else {
        return Ok(vec![]);
    };
    // Earlier saves and some generated arrays omit the trailing cheeks slot.
    if parts.len() == CHEEKS {
        let cheeks = PRESETS
            .iter()
            .find(|p| p[..10] == parts[..10])
            .map_or(0, |p| p[CHEEKS]);
        parts.push(cheeks);
    } else {
        super::mob::add_default_cheeks(&mut parts);
    }
    Ok(if valid(&parts) { parts } else { vec![] })
}

#[uniffi::export]
pub fn default_avatar(id: String) -> Vec<u32> {
    let seed = id
        .bytes()
        .fold(0u32, |s, b| s.wrapping_mul(31).wrapping_add(u32::from(b)));
    let mut parts = PRESETS[seed as usize % PRESETS.len()];
    parts[10] = (seed / 9) % 10;
    // The fallback has no age or appearance information.
    parts[CHEEKS] = 0;
    parts.to_vec()
}

// Fragments have a common 240-unit canvas. A comment starts each named variant.
static ART: LazyLock<HashMap<&str, &str>> = LazyLock::new(|| {
    include_str!("../art/portrait.svg.in")
        .split("<!-- ")
        .skip(1)
        .chain(include_str!("../art/mobs.svg.in").split("<!-- ").skip(1))
        .map(|s| s.split_once(" -->").expect("portrait layer name"))
        .collect()
});

fn blend(a: u32, b: u32, percent: u32) -> u32 {
    [0, 8, 16]
        .into_iter()
        .map(|shift| {
            let channel = |rgb: u32| (rgb >> shift) & 255u32;
            ((channel(a) * (100 - percent) + channel(b) * percent + 50) / 100) << shift
        })
        .sum()
}

fn portrait(parts: &[u32]) -> Option<String> {
    if !valid(parts) {
        return None;
    }
    let mob = super::mob::design(parts);
    let (hair, eye, skin, bg, gear) = match mob {
        Some((_, [skin, gear, eye, bg, hair])) => (hair, eye, skin, bg, gear),
        None => (
            PALETTES[0][parts[6] as usize],
            PALETTES[1][parts[7] as usize],
            PALETTES[2][parts[8] as usize],
            PALETTES[3][parts[10] as usize],
            0,
        ),
    };
    let mut svg = format!(
        r##"<svg xmlns="http://www.w3.org/2000/svg" xmlns:xlink="http://www.w3.org/1999/xlink" width="240" height="240" stroke-linecap="round" stroke-linejoin="round"><rect width="240" height="240" fill="#{bg:06x}"/>"##
    );
    if let Some((style, _)) = mob {
        if let Some(base) = style.person {
            let mut person = PRESETS[base];
            person[3] = style.outfit;
            person[4] = 1;
            person[CHEEKS] = parts[6];
            // Keep the hair silhouette below the hat or helmet.
            if matches!(style.art, "witch" | "knight") {
                svg.push_str(r##"<defs><clipPath id="brim"><path d="M0 91Q120 74 240 91V240H0Z"/></clipPath></defs><g clip-path="url(#brim)">"##);
                draw_person(&mut svg, &person, true);
                svg.push_str("</g>");
            } else {
                draw_person(&mut svg, &person, true);
            }
        }
        if !style.art.is_empty() {
            svg.push_str(ART.get(style.art)?);
        }
    } else {
        draw_person(&mut svg, parts, false);
    }
    svg.push_str("</svg>");
    let blush = blend(skin, 0xff514b, 45);
    let base = if mob.is_some_and(|(s, _)| s.person.is_none()) {
        skin
    } else {
        hair
    };
    for (key, color) in [
        ("{gear}", gear),
        ("{gearLow}", blend(gear, 0x281932, 38)),
        ("{gearHi}", blend(gear, 0xfff2da, 46)),
        ("{body}", skin),
        ("{accent}", eye),
        ("{hair}", hair),
        ("{low}", blend(base, 0x321d46, 32)),
        ("{dark}", blend(hair, 0x281932, 60)),
        ("{hi}", blend(base, 0xfff5d8, 58)),
        ("{eye}", eye),
        ("{iris}", blend(eye, 0x382336, 55)),
        ("{spark}", blend(eye, 0xffefa3, 66)),
        ("{skin}", skin),
        ("{shade}", blend(skin, 0xad3c36, 25)),
        ("{blush}", blush),
        ("{soft}", blend(blush, skin, 45)),
        ("{glow}", blend(skin, 0xffe9ca, 65)),
    ] {
        svg = svg.replace(key, &format!("#{color:06x}"));
    }
    Some(svg)
}

fn draw_person(svg: &mut String, parts: &[u32], recolor: bool) {
    for (name, slot) in [
        ("back", 0),
        ("coat", 3),
        ("neck", 0),
        ("outfit", 3),
        ("face", 9),
        ("cheeks", CHEEKS),
        ("beard", 5),
        ("eyes", 1),
        ("mouth", 2),
        ("glasses", 4),
        ("hair", 0),
        ("jewel", 4),
    ] {
        let variant = if name == "neck" { 0 } else { parts[slot] };
        if let Some(layer) = ART.get(format!("{name}{variant}").as_str()) {
            if recolor && matches!(name, "coat" | "outfit") {
                svg.push_str(&tint_clothes(layer));
            } else {
                svg.push_str(layer);
            }
        }
    }
}

fn tint_clothes(layer: &str) -> String {
    let mut out = layer.to_owned();
    for (tone, colors) in [
        (
            "{gear}",
            "9ba2bb 74873f e89728 a53837 226c71 849c47 f4ad38 bc4438",
        ),
        ("{gearHi}", "d8deed 60b5a7 c4cc69 b0bf5d ffdf78 f37843"),
        ("{gearLow}", "134354 5c743c 792834"),
    ] {
        for color in colors.split_whitespace() {
            out = out.replace(&format!("#{color}"), tone);
        }
    }
    out
}

#[uniffi::export]
pub fn avatar_png(parts: Vec<u32>, size: u32) -> Option<Vec<u8>> {
    if !(1..=512).contains(&size) {
        return None;
    }
    let tree = usvg::Tree::from_str(&portrait(&parts)?, &usvg::Options::default()).ok()?;
    let mut pixels = tiny_skia::Pixmap::new(size, size)?;
    let scale = size as f32 / 240.;
    resvg::render(
        &tree,
        tiny_skia::Transform::from_scale(scale, scale),
        &mut pixels.as_mut(),
    );
    pixels.encode_png().ok()
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::{World, parse_page, parse_revision, parse_world};

    #[test]
    fn validates_and_renders_all_parts() {
        let slots = avatar_slots();
        for (i, slot) in slots.iter().enumerate() {
            assert!(slot.colors.is_empty() || slot.colors.len() == slot.labels.len());
            let mut alternatives = std::collections::HashSet::new();
            for j in 0..slot.labels.len() {
                let mut parts = PRESETS[0];
                parts[i] = j as u32;
                let svg = portrait(&parts).unwrap();
                assert!(!svg.contains('{'));
                let bytes = avatar_png(parts.to_vec(), 96).unwrap();
                assert!(bytes.starts_with(b"\x89PNG"));
                assert!(alternatives.insert(bytes), "{} {j}", slot.name);
            }
        }
        for preset in PRESETS {
            assert!(valid(&preset));
        }
        assert!(avatar_png(vec![0; 10], 90).is_none());
        assert!(avatar_png(vec![11; 11], 90).is_none());
        assert!(avatar_png(PRESETS[0].to_vec(), 513).is_none());
    }

    #[test]
    fn cheeks_are_independent_of_the_eyes_and_behind_the_beard() {
        for mut parts in PRESETS {
            parts[CHEEKS] = 0;
            let mut plain = String::new();
            draw_person(&mut plain, &parts, false);
            assert!(!plain.contains("{blush}") && !plain.contains("{soft}"));
            let mut variants = std::collections::HashSet::new();
            for level in 0..=2 {
                parts[CHEEKS] = level;
                assert!(variants.insert(avatar_png(parts.to_vec(), 40).unwrap()));
            }
            parts[CHEEKS] = 3;
            assert!(!valid(&parts));
        }
        let mut bearded = PRESETS[3];
        bearded[CHEEKS] = 2;
        let mut svg = String::new();
        draw_person(&mut svg, &bearded, false);
        assert!(svg.find(ART["cheeks2"]).unwrap() < svg.find(ART["beard1"]).unwrap());
    }

    #[test]
    fn mob_cheeks_default_to_children_only_and_can_be_overridden() {
        for style in crate::mob_styles() {
            let mut p = style.parts;
            if style.has_hair {
                let child = matches!(style.name.as_str(), "少年" | "少女");
                assert_eq!(p[6], if child { 2 } else { 0 });
                let old = serde_json::json!({"name":style.name, "parts": &p[..6]});
                assert_eq!(
                    serde_json::from_value::<crate::MobPortrait>(old)
                        .unwrap()
                        .parts,
                    p
                );
                let normal = avatar_png(p.clone(), 120).unwrap();
                p[6] = 1;
                assert_ne!(avatar_png(p.clone(), 120).unwrap(), normal);
                p[6] = 3;
            } else {
                p.push(1);
            }
            assert!(!valid(&p));
        }
    }

    #[test]
    fn generated_portraits_stay_local_and_survive_edits() {
        let mut w = parse_world(r#"{"title":"港","setting":"秋","situation":"夜","player":"リン","pages":[
        {"title":"リン","category":"人物","avatar":[2,2,2,2,2,0,2,2,2,1,2],"sections":[{"heading":"容姿","body":"黒髪"}]},
        {"title":"カイ","category":"人物","avatar":{"broken":true},"sections":[{"heading":"役","body":"町人"}]},
        {"title":"ユナ","category":"人物","avatar":[0,0,0,0,0,0,0,0,0,0,0,1],"sections":[{"heading":"役","body":"案内人"}]},
        {"title":"船","category":"場所","avatar":[0,0,0,0,0,0,0,0,0,0,0],"sections":[{"heading":"場所","body":"海"}]}]}"#.into()).unwrap();
        assert_eq!(w.pages[0].avatar, PRESETS[2]);
        assert!(valid(&w.pages[1].avatar));
        assert_eq!(w.pages[1].avatar[CHEEKS], 0);
        assert_eq!(w.pages[2].avatar[CHEEKS], 1);
        assert!(w.pages[3].avatar.is_empty());
        let other = w.pages[1].clone();
        w.pages[0].avatar = PRESETS[4].to_vec();
        assert!(!w.context().unwrap().contains("avatar"));
        let mut suggestion = w.pages[0].clone();
        suggestion.avatar = PRESETS[3].to_vec();
        suggestion.title = "リナ".into();
        let json = serde_json::to_string(&suggestion).unwrap();
        assert_eq!(
            parse_page(json.clone(), w.clone(), w.player.clone())
                .unwrap()
                .avatar,
            PRESETS[4]
        );
        let w = parse_revision(format!(r#"{{"pages":[{json}]}}"#), w).unwrap();
        let w = World::decode(w.encode().unwrap()).unwrap();
        assert_eq!(w.pages[0].avatar, PRESETS[4]);
        assert_eq!(w.pages[1], other);
        assert_eq!(w.pages[2].avatar[CHEEKS], 1);
    }
}
