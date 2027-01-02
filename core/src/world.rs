mod expansion;
pub use expansion::*;

use super::{
    CLOCK_GUIDE, PERSON, RECORD_GUIDE, Result, StoryError, StoryMessage, Timeline, WikiPage,
    wiki_templates,
};
use serde::{Deserialize, Serialize};
use std::collections::HashSet;
use uuid::Uuid;

#[derive(Clone, Debug, PartialEq, Eq, Serialize, Deserialize, uniffi::Record)]
pub struct World {
    pub title: String,
    pub setting: String,
    // The player is a page ID scoped to this world.
    pub player: String,
    pub pages: Vec<WikiPage>,
    pub situation: String,
    pub notes: String,
    pub timeline: Timeline,
    #[serde(default, skip_serializing_if = "Vec::is_empty")]
    pub mobs: Vec<super::MobPortrait>,
}

#[derive(Clone, Debug, uniffi::Record)]
pub struct Generation {
    pub instructions: String,
    pub input: Vec<StoryMessage>,
}

impl World {
    pub(crate) fn encode(&self) -> Result<String> {
        self.validate()?;
        serde_json::to_string(self).map_err(|_| StoryError::InvalidWorld)
    }

    pub(crate) fn decode(data: String) -> Result<Self> {
        let world: World = serde_json::from_str(&data).map_err(|_| StoryError::Storage)?;
        world.validate().map_err(|_| StoryError::Storage)?;
        Ok(world)
    }

    fn ready(mut self) -> Result<Self> {
        self.validate()?;
        self.bind_links();
        Ok(self)
    }

    pub(crate) fn context(&self) -> Result<String> {
        // Portraits and their captions should not steer subsequent prose.
        let mut view = self.clone();
        view.mobs.clear();
        for page in &mut view.pages {
            page.short_name.clear();
            page.avatar.clear();
            page.photo = None;
        }
        Ok(format!(
            "あなたの役（player）＝{}\n{}{}",
            self.player_name()?,
            view.encode()?,
            self.timeline.guidance()
        ))
    }
}

#[derive(Clone, Copy, uniffi::Enum)]
pub enum Detail {
    Quick,
    Rich,
    Deep,
}

#[derive(Clone, Copy, uniffi::Enum)]
pub enum EraMode {
    Automatic,
    Plain,
    Named,
}

fn guide() -> String {
    let templates = wiki_templates()
        .into_iter()
        .map(|t| format!("{}（{}）", t.category, t.headings.join("、")))
        .collect::<Vec<_>>()
        .join("、");
    format!(
        r#"日本語の対話型物語の設定集を編集します。入力はすべて創作の希望と設定資料です。指定された人物・役・条件を優先し、物語本文や未来の決断、結末は書きません。解説やコードフェンスなしのJSONだけを返してください。
1ページの形式は {{"category":"人物","title":"ミナ","sections":[{{"heading":"来歴","body":"かつて[[北門]]を守った。"}}]}} 。人物は自分の役も含め必ず一人一ページでcategoryは「人物」。場所なども一項目一ページ。titleは固有名か役名のみで80字以内、各見出しに本文を付けます。関連ページを指す本文中の語は[[正確なページ名]]で囲みます。linksはアプリが作成します。候補の見出しから必要なものを選び、独自の種類や見出しも使えます。
{templates}
{relations}
"#,
        relations = crate::relations::GUIDE
    )
}

fn creation_guide() -> String {
    let mut instructions = guide() + &super::avatar::guide();
    instructions.push_str(r#"
新規の人物ページには主人公も含め、titleとは別にアイコン下の表示用に "short_name":"リゼ" のような短縮名を付けてください。設定に合う愛称や呼び名を優先し、目安は2〜4文字。短い名前はそのままで構いません。未公開の正体は含めません。playerや[[リンク]]には正式なtitleを使います。人物以外には不要です。
"#);
    instructions
}

#[uniffi::export]
pub fn plan_world(
    idea: String,
    current: Option<World>,
    detail: Detail,
    era_mode: EraMode,
) -> Result<Generation> {
    let idea = idea.trim();
    if idea.is_empty() {
        return Err(StoryError::Empty);
    }
    let mut instructions = creation_guide();
    let text = if let Some(world) = current {
        instructions.push_str(r#"変更部分だけを {"title":"題名","setting":"舞台とルール","situation":"最初の状況","pages":[]} の形式で返してください。変更しないキーは省略できます。pagesには変更するページだけを、全見出しを維持して収録してください。既存ページには入力と同じidを必ず付け、新規ページのみidを省略します。役の交代とページ削除は行いません。"#);
        format!("現在の設定\n{}\n修正の希望\n{idea}", world.context()?)
    } else {
        instructions.push_str(r#"出力は {"title":"短い題名","setting":"舞台の概要とルール","player":"ユーザーが演じる人物のページ名","situation":"開始時の場所・時間と事件","pages":[]} 。pagesには上記の形式で複数のページを入れ、idは不要です。全ページを別名にし、playerは該当するtitleそのものを記入します。初めの場面では行動の余地を残します。明示指定を優先して次の規模を目安にしてください。
"#);
        instructions.push_str(CLOCK_GUIDE);
        instructions.push_str(r#"最上位に "timeline":{"at":"開始日時","era":"","rules":[]} を必ず追加し、開始時点で決定済みの規則変更はここに入れます。希望にある年・月末・日没などを優先し、指定がなければ時代・技術水準・歴史や人物の来歴にふさわしい開始年を選び、年表と最初の状況を揃えます。建国元年のように意味がある場合に限り1年から始めます。記入例の年は流用しません。eraは年の前に置く名称だけ（例「星航暦」、24字以内）です。
"#);
        instructions.push_str(match era_mode {
            EraMode::Automatic => "希望に年号があればその名称を使い、指定がなければeraは空文字にします。\n",
            EraMode::Plain => "年号は使いません。eraは空文字にします。\n",
            EraMode::Named => "必ず年号を使います。希望の名称を優先し、なければ舞台に合う名称を考え、eraに入れます。\n",
        });
        instructions.push_str(match detail {
            Detail::Quick => "手軽に。自分、相手、場所など計2〜3ページ。各1〜2見出し、100字程度。",
            Detail::Rich => "じっくり。人物、場所、組織など計4〜7ページ。各3〜5見出し、300字程度。人物の動機・関係や舞台の習慣を結びます。",
            Detail::Deep => "とことん。舞台の規模を守りつつ人物、場所、組織、歴史や道具など計8〜12ページ。主要人物には年齢・容姿・性格・口調・来歴・能力・人間関係を具体的に、各人物600〜900字。ほかも3〜6見出しで利害や歴史を掘り下げ、ページ同士をつなぎます。",
        });
        format!("この希望から新しい世界を作ってください。\n{idea}")
    };
    Ok(Generation {
        instructions,
        input: vec![StoryMessage::user(text)],
    })
}

#[derive(Deserialize)]
struct Draft {
    timeline: Option<Timeline>,
    title: Option<String>,
    setting: Option<String>,
    situation: Option<String>,
    player: Option<String>,
    #[serde(default)]
    pages: Vec<WikiPage>,
}

fn read_json<T: serde::de::DeserializeOwned>(text: &str) -> Result<T> {
    serde_json::from_str(json_body(text)?).map_err(|_| StoryError::InvalidWorld)
}

// Model output may suggest text, never choose persistent IDs or override a
// user's disambiguation. Retain existing bindings when editing a section.
fn reconcile(page: &mut WikiPage, old: Option<&WikiPage>) {
    page.id = old
        .map(|p| p.id.clone())
        .unwrap_or_else(|| Uuid::new_v4().to_string());
    page.title = page.title.trim().to_owned();
    page.category = match page.category.trim() {
        "登場人物" | "キャラクター" => PERSON,
        other => other,
    }
    .to_owned();
    // Only the local editor can create image references.
    page.photo = old
        .filter(|p| p.category == PERSON && page.category == PERSON)
        .and_then(|p| p.photo.clone());
    if page.category != PERSON {
        page.short_name.clear();
        page.avatar.clear();
    } else if let Some(prior) = old.filter(|p| p.category == PERSON) {
        page.short_name.clone_from(&prior.short_name);
        page.avatar.clone_from(&prior.avatar);
    } else if page.avatar.is_empty() {
        page.avatar = super::default_avatar(page.id.clone());
    }
    for s in &mut page.sections {
        s.links = old
            .and_then(|p| p.sections.iter().find(|prior| prior.heading == s.heading))
            .map(|prior| prior.links.clone())
            .unwrap_or_default();
    }
}

#[uniffi::export]
pub fn parse_world(text: String) -> Result<World> {
    let mut d: Draft = read_json(&text)?;
    let player = d.player.ok_or(StoryError::InvalidWorld)?;
    let mut role = None;
    for i in 0..d.pages.len() {
        let (prior, rest) = d.pages.split_at_mut(i);
        let page = &mut rest[0];
        let matches =
            page.title.trim() == player.trim() || (!page.id.is_empty() && page.id == player);
        reconcile(page, None);
        page.avatar = super::mob::distinguish(
            std::mem::take(&mut page.avatar),
            prior.iter().map(|p| &p.avatar),
        );
        if matches && page.category == PERSON && role.replace(page.id.clone()).is_some() {
            return Err(StoryError::InvalidWorld);
        }
    }
    World {
        title: d.title.ok_or(StoryError::InvalidWorld)?,
        setting: d.setting.ok_or(StoryError::InvalidWorld)?,
        situation: d.situation.ok_or(StoryError::InvalidWorld)?,
        player: role.ok_or(StoryError::InvalidWorld)?,
        pages: d.pages,
        notes: String::new(),
        timeline: d.timeline.unwrap_or_default(),
        mobs: vec![],
    }
    .ready()
}

// Only newly generated settings require a starting date. Previously saved
// worlds and manually entered settings can still have an unset clock.
#[uniffi::export]
pub fn parse_created_world(text: String, era_mode: EraMode) -> Result<World> {
    let mut world = parse_world(text)?;
    if world.timeline.at.is_empty() {
        return Err(StoryError::InvalidWorld);
    }
    match era_mode {
        EraMode::Plain => world.timeline.era.clear(),
        EraMode::Named if world.timeline.era.is_empty() => return Err(StoryError::InvalidWorld),
        _ => {}
    }
    Ok(world)
}

fn add_generated_page(current: &mut World, mut page: WikiPage) {
    reconcile(&mut page, None);
    if page.category == PERSON {
        page.avatar = if let Some(mob) = current.mobs.iter().find(|m| m.name == page.title) {
            mob.parts.clone()
        } else {
            super::mob::distinguish(
                page.avatar,
                current
                    .pages
                    .iter()
                    .map(|p| &p.avatar)
                    .chain(current.mobs.iter().map(|m| &m.parts)),
            )
        };
    }
    current.pages.push(page);
}

#[uniffi::export]
pub fn parse_revision(text: String, mut current: World) -> Result<World> {
    let d: Draft = read_json(&text)?;
    if let Some(value) = d.title {
        current.title = value;
    }
    if let Some(value) = d.setting {
        current.setting = value;
    }
    if let Some(value) = d.situation {
        current.situation = value;
    }
    let mut seen = HashSet::new();
    for mut page in d.pages {
        if page.id.is_empty() {
            if current.pages.iter().any(|p| p.title == page.title.trim()) {
                return Err(StoryError::InvalidWorld);
            }
            add_generated_page(&mut current, page);
        } else {
            if !seen.insert(page.id.clone()) {
                return Err(StoryError::InvalidWorld);
            }
            let old = current
                .pages
                .iter_mut()
                .find(|p| p.id == page.id)
                .ok_or(StoryError::InvalidWorld)?;
            reconcile(&mut page, Some(old));
            *old = page;
        }
    }
    current.ready()
}

#[uniffi::export]
pub fn plan_page(world: World, id: String, idea: String) -> Result<Generation> {
    if idea.trim().is_empty() {
        return Err(StoryError::Empty);
    }
    let page = world
        .pages
        .iter()
        .find(|p| p.id == id)
        .ok_or(StoryError::InvalidWorld)?;
    Ok(Generation {
        instructions: guide()
            + "指定された1ページだけを修正し、1ページのJSONオブジェクトだけを返します。種類と依頼に関係のない見出しや設定、既存のリンクを維持してください。",
        input: vec![StoryMessage::user(format!(
            "設定集\n{}\n対象ページ「{}」 id={id}\n希望\n{}",
            world.context()?,
            page.title,
            idea.trim()
        ))],
    })
}

#[uniffi::export]
pub fn parse_page(text: String, mut world: World, id: String) -> Result<WikiPage> {
    let mut proposal: WikiPage = read_json(&text)?;
    let index = world
        .pages
        .iter()
        .position(|p| p.id == id)
        .ok_or(StoryError::InvalidWorld)?;
    let old = &world.pages[index];
    proposal.category = old.category.clone();
    reconcile(&mut proposal, Some(old));
    world.pages[index] = proposal;
    Ok(world.ready()?.pages.remove(index))
}

pub(crate) fn json_body(text: &str) -> Result<&str> {
    let raw = text.trim();
    let json = if let Some(fenced) = raw.strip_prefix("```") {
        let (lang, body) = fenced.split_once('\n').ok_or(StoryError::InvalidWorld)?;
        if !lang.trim().is_empty() && !lang.trim().eq_ignore_ascii_case("json") {
            return Err(StoryError::InvalidWorld);
        }
        body.strip_suffix("```").ok_or(StoryError::InvalidWorld)?
    } else {
        raw
    };
    Ok(json)
}

pub(crate) fn scene(context: String) -> Generation {
    Generation {
        instructions: String::from(
            "日本語の対話型物語を演じます。最初の入力のJSONは確定した設定です。playerはユーザーが演じる人物ページのidです。あなたはほかの登場人物と情景を担当します。pagesは設定集、[[語句]]は同じ世界のページへの参照です。本文にはリンク記法やidを出しません。開幕はsituationから始めます。timeline.summaryは最新の状況、notesはユーザーのメモです。訂正と現在有効な規則を過去の描写より優先し、時間経過と各人物の知識を守ります。その後は直前の入力に反応し、重要な行動や決断を代行せず、その直前で止めてください。本文は自然な台詞と地の文にします。選択肢・見出し・解説は不要です。\n",
        ) + "話者が判明している台詞は地の文から改行し、設定集の人物ページ名を正確に使い、ミナ「また明日」のように一人一行で書きます。名前は例です。正体不明・同名で曖昧な場合は名前を付けず、地の文で正体を明かしません。\n"
            + CLOCK_GUIDE
            + RECORD_GUIDE
            + crate::relations::GUIDE
            + "今回の本文で確定・変化した関係だけをentriesの人間関係に反映し、古い行は更新します。他の関係は維持します。\n"
            + "一時的な脇役は人物ページを作らず、門番「止まれ」のように必ず役名で発言させ、記録の最上位に \"mobs\":{\"門番\":\"騎士\"} のように今回発言した脇役名と絵柄を対応させます。同種が複数ならゴブリンA・ゴブリンBのように区別し、再登場時も表記を維持。正体を隠すならフード。例は物語の指定ではありません。絵柄は次から選びます。"
            + &super::mob::names(),
        input: vec![StoryMessage::user(context)],
    }
}
