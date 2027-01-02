//! Possessions belong to the scene path. A separate last-observed view keeps
//! offstage events out of the reader's inventory and suggestion requests.
use crate::attributes::{Purchase, WalletRef};
use crate::{PERSON, Result, StoryError, StorySnapshot, StoryStore, World};
use rusqlite::{Connection, OptionalExtension, params};
use serde::{Deserialize, Serialize};
use std::collections::BTreeMap;

mod storage;
pub(crate) use storage::{actual, context, rewind, save};
pub(crate) struct Settlement {
    pub charges: Vec<Purchase>,
    pub before: Vec<Belonging>,
    pub after: Vec<Belonging>,
}
#[cfg(test)]
mod tests;

const INVALID: StoryError = StoryError::InvalidInventory;
const LAST: u32 = u32::MAX;

pub(crate) const GUIDE: &str = r#"
持ち物は【記録】の任意のinventory配列で管理。冒頭や初登場で世界観に合う初期の品、身につける部位（空きも）を考え、以後は実際に成立した変化だけを順に最大16件。現代なら制服やスマホなど。提案・予定・拒否では変更しない。手動修正を含む現在の記録を過去の記述より優先。置き場所に戻るまで取り出せず、破損・変装・贈り物・再会時の装いを自然に描写する。装備品は携帯品と二重に作らない。設定集の道具には由来や使い方だけを記す。
{"op":"slots","labels":["右手","左手","首"]} 主人公の装備部位を追加。主人公の装備でも自動追加。
{"op":"gain","owner":"@player","name":"髪飾り","qty":1,"slot":"髪","public":true,"note":"母から譲り受けた","evidence":"本文の引用"} 新しい品。ownerは人物ページidか@player。既存の道具ページはtoolにidを指定。slotまたはplace（置き場所）は任意。
既存品は品物idで指定。各操作にpublicとnote（経緯80字以内）を付け、公開時はevidenceに今回の本文をそのまま160字以内で引用。本人の品は公開。知らないNPCの品や別行動はpublic:false。非公開の品や変化は明かされるまで本文・要約・ダイス・設定・公開記録に出さない。目撃して初めて知った時はshowで現在の姿を公開。
{"op":"give","id":"品物id","owner":"人物id","public":true,"note":"旅立ちにリゼへ贈った","evidence":"リゼは髪飾りを受け取った"} 全量を譲渡（一部ならqty）。noteに誰から誰へ渡したかを残し、受け取った場面を引用。ほかの操作も同様にpublic,note,evidenceを付ける。moreはqty個追加、useはqty個消費、wearはslotに装備（1個のみ、先客は先にcarryで外す）、carryは携帯に戻す、leaveはplaceに置く、breakは破損、repairは修理、showは判明。装備中や置いた品を渡す前に携帯に戻す。
買い物は主人公のmoneyで支払う。gainかmoreにprice（1個の正の整数価格）を付ける。財布が複数ならwalletに支払元の項目idを指定。店側の残高も追うならmerchantに入金先の項目idを指定。新設時はどちらも {"page":"ページid","currency":"G"} で指定可。端末がpayの後に数量分の代金を決済するので二重記録しない。
"#;

#[derive(Clone, Debug, PartialEq, Eq, Serialize, Deserialize, uniffi::Record)]
pub struct Belonging {
    pub id: String,
    pub owner: String,
    pub name: String,
    pub tool: Option<String>,
    pub qty: u32,
    pub slot: String,
    pub place: String,
    pub broken: bool,
    pub origin: String,
}

#[derive(Debug, uniffi::Record)]
pub struct Inventory {
    pub items: Vec<Belonging>,
    pub slots: Vec<String>,
}

#[derive(Debug, uniffi::Record)]
pub struct ItemMemory {
    pub turn: u32,
    pub note: String,
}

#[derive(Clone, Default, Serialize, Deserialize)]
struct Pack {
    actual: Vec<Belonging>,
    known: Vec<Belonging>,
    slots: Vec<String>,
}

#[derive(Deserialize)]
pub(crate) struct Change {
    #[serde(default)]
    public: bool,
    #[serde(default)]
    note: String,
    #[serde(default)]
    evidence: String,
    #[serde(flatten)]
    action: Action,
}

#[derive(Deserialize)]
#[serde(tag = "op", rename_all = "snake_case", deny_unknown_fields)]
enum Action {
    Slots {
        labels: Vec<String>,
    },
    Gain {
        owner: String,
        name: String,
        qty: u32,
        tool: Option<String>,
        #[serde(default)]
        slot: String,
        #[serde(default)]
        place: String,
        price: Option<i64>,
        wallet: Option<WalletRef>,
        merchant: Option<WalletRef>,
    },
    More {
        id: String,
        qty: u32,
        price: Option<i64>,
        wallet: Option<WalletRef>,
        merchant: Option<WalletRef>,
    },
    Use {
        id: String,
        qty: u32,
    },
    Give {
        id: String,
        owner: String,
        qty: Option<u32>,
    },
    Wear {
        id: String,
        slot: String,
    },
    Carry {
        id: String,
    },
    Leave {
        id: String,
        place: String,
    },
    Break {
        id: String,
    },
    Repair {
        id: String,
    },
    Show {
        id: String,
    },
}

fn valid(s: &str, size: usize) -> bool {
    crate::people::valid(s, size) && !s.chars().any(char::is_control)
}

fn person(world: &World, key: &str) -> Result<String> {
    if key == "@player" {
        return Ok(world.player.clone());
    }
    world
        .pages
        .iter()
        .find(|p| p.category == PERSON && p.id == key)
        .map(|p| p.id.clone())
        .ok_or(INVALID)
}

fn tool(world: &World, name: &str, key: Option<String>) -> Result<Option<String>> {
    let mut pages = world.pages.iter().filter(|p| p.category == "道具");
    if let Some(id) = key {
        return pages.any(|p| p.id == id).then_some(Some(id)).ok_or(INVALID);
    }
    let mut matching = pages.filter(|p| p.title == name);
    let first = matching.next();
    Ok(first
        .filter(|_| matching.next().is_none())
        .map(|p| p.id.clone()))
}

impl Belonging {
    fn check(&self, items: &[Self]) -> Result<()> {
        if !self.slot.is_empty()
            && (!valid(&self.slot, 24)
                || self.qty != 1
                || !self.place.is_empty()
                || items
                    .iter()
                    .any(|x| x.owner == self.owner && x.slot == self.slot && x.id != self.id))
            || !self.place.is_empty() && (!valid(&self.place, 60) || self.qty == 0)
        {
            return Err(INVALID);
        }
        Ok(())
    }
}

impl Pack {
    fn add_slot(&mut self, label: String) -> Result<()> {
        if !valid(&label, 24) {
            return Err(INVALID);
        }
        if !self.slots.contains(&label) {
            if self.slots.len() >= 32 {
                return Err(INVALID);
            }
            self.slots.push(label);
        }
        Ok(())
    }

    fn observe(&mut self, item: Belonging, player: &str) -> Result<()> {
        if !item.slot.is_empty() {
            if item.owner == player {
                self.add_slot(item.slot.clone())?;
            }
            // Seeing another item in the same slot supersedes stale observations.
            for old in &mut self.known {
                if old.owner == item.owner && old.slot == item.slot {
                    old.slot.clear();
                }
            }
        }
        if let Some(old) = self.known.iter_mut().find(|x| x.id == item.id) {
            *old = item;
        } else {
            self.known.push(item);
        }
        Ok(())
    }

    fn apply(
        &mut self,
        world: &World,
        action: Action,
        note: &str,
        public: bool,
        evidence: &str,
        charges: &mut Vec<Purchase>,
    ) -> Result<Vec<String>> {
        let mut charge = |owner: &str,
                          name: &str,
                          qty: u32,
                          price: Option<i64>,
                          wallet: Option<WalletRef>,
                          merchant: Option<WalletRef>|
         -> Result<()> {
            if let Some(unit) = price {
                if unit <= 0 || owner != world.player || !public {
                    return Err(INVALID);
                }
                charges.push(Purchase {
                    title: format!("{name} × {qty}"),
                    evidence: evidence.to_owned(),
                    merchant,
                    wallet,
                    total: unit.checked_mul(qty.into()).ok_or(INVALID)?,
                });
            } else if wallet.is_some() || merchant.is_some() {
                return Err(INVALID);
            }
            Ok(())
        };
        let mut changed = Vec::new();
        let index = match action {
            Action::Slots { labels } => {
                if labels.is_empty() || labels.len() > 32 {
                    return Err(INVALID);
                }
                for label in labels {
                    self.add_slot(label)?;
                }
                return Ok(changed);
            }
            Action::Gain {
                owner,
                name,
                qty,
                tool: key,
                slot,
                place,
                price,
                wallet,
                merchant,
            } => {
                let owner = person(world, &owner)?;
                if !valid(&name, 60) || qty == 0 {
                    return Err(INVALID);
                }
                charge(&owner, &name, qty, price, wallet, merchant)?;
                self.actual.push(Belonging {
                    id: uuid::Uuid::new_v4().to_string(),
                    owner,
                    tool: tool(world, &name, key)?,
                    name,
                    qty,
                    slot,
                    place,
                    broken: false,
                    origin: note.into(),
                });
                self.actual.len() - 1
            }
            ref op => {
                let id = match op {
                    Action::More { id, .. }
                    | Action::Use { id, .. }
                    | Action::Give { id, .. }
                    | Action::Wear { id, .. }
                    | Action::Carry { id }
                    | Action::Leave { id, .. }
                    | Action::Break { id }
                    | Action::Repair { id }
                    | Action::Show { id } => id,
                    _ => unreachable!(),
                };
                let index = self
                    .actual
                    .iter()
                    .position(|i| &i.id == id && (i.qty > 0 || matches!(op, Action::Show { .. })))
                    .ok_or(INVALID)?;
                let item = &mut self.actual[index];
                if !public && item.owner == world.player {
                    return Err(INVALID);
                }
                match action {
                    Action::More {
                        qty,
                        price,
                        wallet,
                        merchant,
                        ..
                    } if qty > 0 && item.place.is_empty() => {
                        charge(&item.owner, &item.name, qty, price, wallet, merchant)?;
                        item.qty = item.qty.checked_add(qty).ok_or(INVALID)?;
                    }
                    Action::Use { qty, .. } if qty > 0 && item.place.is_empty() && !item.broken => {
                        item.qty = item.qty.checked_sub(qty).ok_or(INVALID)?;
                        if item.qty == 0 {
                            item.slot.clear();
                        }
                    }
                    Action::Give { owner, qty, .. }
                        if item.place.is_empty() && item.slot.is_empty() =>
                    {
                        let owner = person(world, &owner)?;
                        let count = qty.unwrap_or(item.qty);
                        if count == 0
                            || count > item.qty
                            || item.owner == owner
                            || (!public && owner == world.player)
                        {
                            return Err(INVALID);
                        }
                        if count == item.qty {
                            item.owner = owner;
                            item.origin = note.into();
                        } else {
                            item.qty -= count;
                            let part = Belonging {
                                id: uuid::Uuid::new_v4().to_string(),
                                owner,
                                qty: count,
                                origin: note.into(),
                                ..item.clone()
                            };
                            changed.push(part.id.clone());
                            self.actual.push(part);
                        }
                    }
                    Action::Wear { slot, .. }
                        if item.place.is_empty() && !item.broken && valid(&slot, 24) =>
                    {
                        item.slot = slot
                    }
                    Action::Leave { place, .. } if valid(&place, 60) => {
                        item.slot.clear();
                        item.place = place;
                    }
                    Action::Carry { .. } => {
                        item.slot.clear();
                        item.place.clear();
                    }
                    Action::Break { .. } => item.broken = true,
                    Action::Repair { .. } => item.broken = false,
                    Action::Show { .. } if public => {}
                    _ => return Err(INVALID),
                }
                index
            }
        };
        let item = &self.actual[index];
        if (!public && item.owner == world.player)
            || self.actual.iter().filter(|x| x.qty > 0).count() > 160
        {
            return Err(INVALID);
        }
        item.check(&self.actual)?;
        changed.push(item.id.clone());
        if public {
            for id in &changed {
                let mut seen = self
                    .actual
                    .iter()
                    .find(|i| i.id == *id)
                    .ok_or(INVALID)?
                    .clone();
                // Keep the current owner's acquisition in the live prompt,
                // even long after the gift text leaves recent dialogue.
                // Never copy an unobserved transfer note into the public view.
                if let Some(old) = self.known.iter().find(|x| x.id == *id)
                    && old.owner == seen.owner
                {
                    seen.origin = old.origin.clone();
                } else {
                    seen.origin = note.into();
                }
                self.observe(seen, &world.player)?;
            }
        }
        Ok(changed)
    }
}
