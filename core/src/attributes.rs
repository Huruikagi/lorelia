//! Story-specific attributes. Only a changed scene writes a snapshot. The path
//! of active turns, not the newest scene in the database, determines the value.
use crate::{Result, StoryError, StoryStore, World};
use rusqlite::{Connection, OptionalExtension, params};
use serde::{Deserialize, Serialize};
use std::collections::HashSet;

pub(crate) mod conditions;
mod ledger;
pub(crate) mod recurring;
pub use ledger::WalletEntry;
pub(crate) use ledger::{Purchase, WalletRef};

#[cfg(test)]
mod tests;

const WORLD: &str = "@world";
const MAX_ITEMS: usize = 64;
const INVALID: StoryError = StoryError::InvalidAttribute;

pub(crate) const GUIDE: &str = r#"
継続して追う意味のある数値・状態だけを世界観に応じて管理します。架空の例を初期値にせず、共通能力値は不要。冒頭や初出で必要になったとき、または実際に変化した時だけ【記録】に attributes 配列（各回12操作まで）を追加します。
新規は {"op":"create","page":"ページid","name":"耐久度","public":true,"value":{"kind":"number","amount":8,"min":0,"max":10}}。整数。unit,min,maxは任意。状態なら value は {"kind":"state","label":"待機中","choices":["待機中","出動中"]}（2〜12択）。pageは必ず既存ページのid、世界全体のみ "@world"。新しいページにはidが分かってから設定。同じ対象に同名を再登録しない。新規の値は今回の終了時点。最大64項目。
既存の変更は項目idで {"op":"add","id":"項目id","delta":-300} または {"op":"set","id":"項目id","label":"出動中"}。通常の数値・状態は同じ項目に1回、数値は差分の合計だけ。端末で加算するので残高をdeltaにしません。上下限・選択肢を守り、未遂や予定だけでは変更しません。設定の古い値より現在の項目を優先します。
お金は必ず専用の型で管理し、numberやaddと重複させない。世界に合う通貨を定め、表記を統一。同じ所有者・通貨には残高を一つだけ作る。冒頭や必要な場面の初回、取引前の残高で {"op":"create","page":"人物や組織のページid","name":"旅費","public":true,"value":{"kind":"money","currency":"G","amount":100}}。主人公の財布は公開。NPCや店の非公開資金はfalse。
入出金と送金はattributesに成立した順で {"op":"pay","from":"支払元の項目id","to":"受取先の項目id","amount":30,"note":"白鹿亭の宿代","evidence":"本文から支払いを示す引用"}。外からの入金はfromを、外への支出はtoを省略。金額は正の整数、同一通貨のみ。新しい残高はidの代わりに {"page":"ページid","currency":"G"} でも指定可。公開側のある取引は本文の根拠を160字以内で引用し、80字以内の摘要noteには公開情報だけ。残高不足時は支払い前に止めて相談。品物の購入はinventoryのpriceだけで処理し、payには含めない。
public:true は本人が知り得る公開情報だけ。隠れた警戒度や信頼度などは必ず public:false。語り手専用の項目は反応や描写にだけ反映し、存在・名前・値・idを本文、確認、検索、ダイス、要約、設定集、公開記録に漏らさない。数値や状態を設定本文に重複して記録しません。
"#;

#[derive(Clone, Debug, PartialEq, Eq, Serialize, Deserialize, uniffi::Enum)]
#[serde(tag = "kind", rename_all = "snake_case", deny_unknown_fields)]
pub enum AttributeValue {
    Money {
        amount: i64,
        currency: String,
    },
    Number {
        amount: i64,
        #[serde(default, skip_serializing_if = "String::is_empty")]
        unit: String,
        #[serde(skip_serializing_if = "Option::is_none")]
        min: Option<i64>,
        #[serde(skip_serializing_if = "Option::is_none")]
        max: Option<i64>,
    },
    State {
        label: String,
        choices: Vec<String>,
    },
}

#[derive(Debug, Deserialize)]
#[serde(tag = "op", rename_all = "snake_case", deny_unknown_fields)]
pub(crate) enum Operation {
    Pay(ledger::Payment),
    Create {
        page: String,
        name: String,
        public: bool,
        value: AttributeValue,
    },
    Add {
        id: String,
        delta: i64,
    },
    Set {
        id: String,
        label: String,
    },
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
struct Item {
    id: String,
    page: String,
    name: String,
    public: bool,
    value: AttributeValue,
}

// The only read API exposed to Swift. Never include private rows, even counts.
#[derive(Debug, PartialEq, uniffi::Record)]
pub struct PublicAttribute {
    pub id: String,
    pub page_id: Option<String>,
    pub name: String,
    pub value: AttributeValue,
    pub changed: bool,
    pub previous: Option<AttributeValue>,
}

fn valid(text: &str, max: usize) -> bool {
    !text.is_empty()
        && text.trim() == text
        && text.chars().count() <= max
        && !text.chars().any(char::is_control)
}

impl AttributeValue {
    fn check(&self) -> Result<()> {
        let ok = match self {
            Self::Money { amount, currency } => *amount >= 0 && valid(currency, 12),
            Self::Number {
                amount,
                unit,
                min,
                max,
            } => {
                (unit.is_empty() || valid(unit, 12))
                    && min.is_none_or(|n| *amount >= n)
                    && max.is_none_or(|n| *amount <= n)
            }
            Self::State { label, choices } => {
                (2..=12).contains(&choices.len())
                    && choices.iter().all(|c| valid(c, 32))
                    && choices.iter().collect::<HashSet<_>>().len() == choices.len()
                    && choices.contains(label)
            }
        };
        if ok { Ok(()) } else { Err(INVALID) }
    }
}

fn read(db: &Connection, book: &str, through: u32) -> Result<(Option<u32>, Vec<Item>)> {
    let row = db
        .query_row(
            "SELECT t.ordinal,a.data FROM turns t JOIN scene_attributes a ON t.scene=a.scene
         WHERE t.book=?1 AND t.ordinal<=?2 ORDER BY t.ordinal DESC LIMIT 1",
            params![book, through],
            |r| Ok((r.get::<_, u32>(0)?, r.get::<_, String>(1)?)),
        )
        .optional()?;
    match row {
        None => Ok((None, Vec::new())),
        Some((turn, raw)) => Ok((
            Some(turn),
            serde_json::from_str(&raw).map_err(|_| StoryError::Storage)?,
        )),
    }
}

#[uniffi::export]
impl StoryStore {
    pub fn public_attributes(
        &self,
        revision: String,
        through: u32,
    ) -> Result<Vec<PublicAttribute>> {
        self.current(&revision, |db, book| {
            let (last, rows) = read(db, book, through)?;
            let changed = last == Some(through);
            let prior = if changed && through > 0 {
                read(db, book, through - 1)?.1
            } else {
                vec![]
            };
            Ok(rows
                .into_iter()
                .filter(|a| a.public)
                .map(|item| {
                    let previous = prior.iter().find(|p| p.public && p.id == item.id);
                    let updated = changed && previous.is_none_or(|p| item.value != p.value);
                    PublicAttribute {
                        id: item.id,
                        page_id: (item.page != WORLD).then_some(item.page),
                        name: item.name,
                        value: item.value,
                        changed: updated,
                        previous: previous.filter(|_| updated).map(|p| p.value.clone()),
                    }
                })
                .collect())
        })
    }
}

fn attached(world: &World, page: &str) -> bool {
    page == WORLD || world.pages.iter().any(|p| p.id == page)
}

pub(crate) fn context(
    db: &Connection,
    book: &str,
    through: u32,
    world: &World,
    narrator: bool,
) -> Result<String> {
    let mut text = String::new();
    let (_, rows) = read(db, book, through)?;
    for public in [true, false] {
        if !public && !narrator {
            break;
        }
        let mut group = Vec::new();
        for item in rows
            .iter()
            .filter(|a| a.public == public && attached(world, &a.page))
        {
            let target = world
                .pages
                .iter()
                .find(|p| p.id == item.page)
                .map(|p| p.title.as_str())
                .unwrap_or("世界全体");
            group.push(serde_json::json!({"target":target,"item":item}));
        }
        if !group.is_empty() {
            text.push_str(if public {
                "\n現在の公開項目\n"
            } else {
                "\n語り手専用の項目（非公開）\n"
            });
            text.push_str(&serde_json::to_string(&group).map_err(|_| StoryError::Storage)?);
        }
    }
    if narrator {
        text.push_str(&recurring::context(db, book, through, world)?);
        text.push_str(&conditions::context(db, book, through, world)?);
    }
    Ok(text)
}

fn apply(
    items: &mut Vec<Item>,
    world: &World,
    ops: Vec<Operation>,
) -> Result<Vec<ledger::Payment>> {
    let mut payments = Vec::new();
    if ops.len() > 12 {
        return Err(INVALID);
    }
    let mut touched = HashSet::new();
    for op in ops {
        let item = match op {
            Operation::Pay(payment) => {
                payments.push(payment);
                continue;
            }
            Operation::Create {
                page,
                name,
                public,
                value,
            } => {
                if !valid(&name, 40)
                    || !attached(world, &page)
                    || items.len() >= MAX_ITEMS
                    || items.iter().any(|a| a.page == page && a.name == name)
                {
                    return Err(INVALID);
                }
                if let AttributeValue::Money { currency, .. } = &value
                    && (page == WORLD || (page == world.player && !public)
                        || items.iter().any(|a| a.page == page && matches!(&a.value, AttributeValue::Money { currency: c, .. } if c == currency))) {
                    return Err(StoryError::InvalidPayment);
                }
                items.push(Item {
                    id: uuid::Uuid::new_v4().to_string(),
                    page,
                    name,
                    public,
                    value,
                });
                items.last_mut().ok_or(INVALID)?
            }
            Operation::Add { id, delta } => {
                let item = items.iter_mut().find(|a| a.id == id).ok_or(INVALID)?;
                let AttributeValue::Number { amount, .. } = &mut item.value else {
                    return Err(INVALID);
                };
                *amount = amount.checked_add(delta).ok_or(INVALID)?;
                item
            }
            Operation::Set { id, label } => {
                let item = items.iter_mut().find(|a| a.id == id).ok_or(INVALID)?;
                let AttributeValue::State { label: old, .. } = &mut item.value else {
                    return Err(INVALID);
                };
                *old = label;
                item
            }
        };
        if !touched.insert(item.id.clone()) {
            return Err(INVALID);
        }
        item.value.check()?;
    }
    Ok(payments)
}

// Guard against literal copies of a hidden id or a name/value pair. A word
// like "警戒" or the digit 1 in isolation can legitimately occur in prose.
fn disclosed(item: &Item, text: &str) -> bool {
    if text.contains(&item.id) {
        return true;
    }
    let value = match &item.value {
        AttributeValue::Number { amount, .. } | AttributeValue::Money { amount, .. } => {
            amount.to_string()
        }
        AttributeValue::State { label, .. } => label.clone(),
    };
    text.match_indices(&item.name).any(|(at, _)| {
        let rest = &text[at + item.name.len()..];
        rest.trim_start_matches([' ', '　', 'は', 'が', '=', ':', '：', '「', '（', '(', '・'])
            .starts_with(&value)
    })
}

pub(crate) fn save(
    db: &Connection,
    book: &str,
    scene: i64,
    world: &World,
    changes: (
        Vec<Operation>,
        crate::inventory::Settlement,
        recurring::Patch,
    ),
    public: [&str; 3],
    private: &mut Vec<String>,
) -> Result<()> {
    // The old version of a rewrite has already been removed from turns.
    // The new scene joins the active path only after this function succeeds.
    let mut items = read(db, book, u32::MAX)?.1;
    let original = items.clone();
    items.retain(|a| attached(world, &a.page));
    let (ops, purchases, mut patch) = changes;
    let conditions = std::mem::take(&mut patch.conditions);
    let session = patch.session.clone();
    let mut engine = conditions::Engine::load(db, book, u32::MAX, world)?;
    engine.goods = purchases.before;
    let run = recurring::Run::start(db, book, world, &mut items, patch, &mut engine)?;
    run.check(&items, &ops)?;
    let first_new = items.len();
    let payments = apply(&mut items, world, ops)?;
    let mut ledger = ledger::Ledger::new(&mut items, first_new);
    run.post(&mut ledger);
    ledger.settle(world, payments, purchases.charges, public[0], &run)?;
    let entries = ledger.entries;
    engine.goods = purchases.after;
    engine.resolve(&items, &conditions, world, public[0], &session)?;
    private.extend(engine.save(db, scene, &items, world, conditions, public)?);
    run.save(db, scene, world, &items, public, private)?;
    let hidden = || original.iter().chain(&items).filter(|a| !a.public);
    for a in hidden() {
        if public.iter().any(|text| disclosed(a, text)) {
            return Err(INVALID);
        }
    }
    for a in items.iter().filter(|a| a.public && !original.contains(a)) {
        let leaks = |s: &str| {
            private.iter().any(|fact| s.contains(fact)) || hidden().any(|h| disclosed(h, s))
        };
        if leaks(&a.name)
            || match &a.value {
                AttributeValue::Number { unit, .. } => leaks(unit),
                AttributeValue::Money { currency, .. } => leaks(currency),
                AttributeValue::State { choices, .. } => choices.iter().any(|s| leaks(s)),
            }
        {
            return Err(INVALID);
        }
    }
    for entry in entries {
        if private.iter().any(|fact| entry.note.contains(fact))
            || hidden().any(|h| disclosed(h, &entry.note))
        {
            return Err(StoryError::InvalidPayment);
        }
        entry.save(db, scene)?;
    }
    private.extend(hidden().flat_map(|a| [a.name.clone(), a.id.clone()]));
    if items != original {
        let data = serde_json::to_string(&items).map_err(|_| StoryError::Storage)?;
        db.execute(
            "INSERT INTO scene_attributes(scene,data) VALUES(?1,?2)",
            params![scene, data],
        )?;
    }
    Ok(())
}
