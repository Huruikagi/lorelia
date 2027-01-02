//! Money is stored once in the attribute snapshot. This table is a read-only
//! journal of visible changes on the selected path, never a second balance.
use super::{AttributeValue, Item, valid};
use crate::{Result, StoryError, StoryStore, World};
use rusqlite::{Connection, params};
use serde::Deserialize;
use std::collections::HashSet;

const INVALID: StoryError = StoryError::InvalidPayment;

#[derive(Debug, Deserialize)]
#[serde(untagged, deny_unknown_fields)]
pub(crate) enum WalletRef {
    Id(String),
    Owner { page: String, currency: String },
}

#[derive(Debug, Deserialize)]
#[serde(deny_unknown_fields)]
pub(crate) struct Payment {
    from: Option<WalletRef>,
    to: Option<WalletRef>,
    amount: i64,
    note: String,
    #[serde(default)]
    evidence: String,
}

pub(crate) struct Purchase {
    pub wallet: Option<WalletRef>,
    pub merchant: Option<WalletRef>,
    pub total: i64,
    pub title: String,
    pub evidence: String,
}

#[derive(Debug, PartialEq, uniffi::Record)]
pub struct WalletEntry {
    pub turn: u32,
    pub sequence: u32,
    pub at: String,
    pub note: String,
    pub delta: i64,
    pub balance: i64,
    pub opening: bool,
}

#[uniffi::export]
impl StoryStore {
    pub fn wallet_history(
        &self,
        revision: String,
        wallet: String,
        through: u32,
    ) -> Result<Vec<WalletEntry>> {
        self.current(&revision, |db, book| {
            let mut stmt = db.prepare(
                "SELECT t.ordinal, e.seq, s.at, e.note, e.delta, e.balance, e.opening
                 FROM wallet_entries e JOIN turns t ON t.scene=e.scene
                 JOIN scene_times s ON s.scene=e.scene
                 WHERE e.wallet=?1 AND t.book=?2 AND t.ordinal<=?3
                 ORDER BY t.ordinal DESC,e.seq DESC",
            )?;
            let rows = stmt.query_map(params![wallet, book, through], |r| {
                Ok(WalletEntry {
                    turn: r.get(0)?,
                    sequence: r.get(1)?,
                    at: r.get(2)?,
                    note: r.get(3)?,
                    delta: r.get(4)?,
                    balance: r.get(5)?,
                    opening: r.get(6)?,
                })
            })?;
            Ok(rows.collect::<rusqlite::Result<_>>()?)
        })
    }
}

pub(super) struct Entry {
    wallet: String,
    sequence: usize,
    pub note: String,
    delta: i64,
    balance: i64,
    opening: bool,
}

impl Entry {
    pub fn save(&self, db: &Connection, scene: i64) -> Result<()> {
        db.execute(
            "INSERT INTO wallet_entries(scene,wallet,seq,note,delta,balance,opening)
            VALUES(?1,?2,?3,?4,?5,?6,?7)",
            params![
                scene,
                self.wallet,
                self.sequence as i64,
                self.note,
                self.delta,
                self.balance,
                self.opening
            ],
        )?;
        Ok(())
    }
}

pub(super) struct Ledger<'a> {
    items: &'a mut [Item],
    pub entries: Vec<Entry>,
    sequences: Vec<usize>,
}

impl<'a> Ledger<'a> {
    pub fn new(items: &'a mut [Item], first_new: usize) -> Self {
        let mut ledger = Self {
            sequences: vec![0; items.len()],
            items,
            entries: Vec::new(),
        };
        for i in first_new..ledger.items.len() {
            if let AttributeValue::Money { amount, .. } = ledger.items[i].value {
                ledger.record(i, 0, amount, "記録開始時の残高", true);
            }
        }
        ledger
    }

    pub(super) fn record(
        &mut self,
        idx: usize,
        delta: i64,
        balance: i64,
        note: &str,
        opening: bool,
    ) {
        let wallet = &self.items[idx];
        if !wallet.public {
            return;
        }
        // Local sequence numbers must not expose operations on hidden wallets.
        let sequence = self.sequences[idx];
        self.sequences[idx] += 1;
        self.entries.push(Entry {
            wallet: wallet.id.clone(),
            sequence,
            delta,
            balance,
            note: note.to_owned(),
            opening,
        });
    }

    fn find(&self, key: &WalletRef) -> Result<usize> {
        self.items
            .iter()
            .position(|a| {
                let AttributeValue::Money { currency, .. } = &a.value else {
                    return false;
                };
                match key {
                    WalletRef::Id(id) => a.id == *id,
                    WalletRef::Owner { page, currency: c } => a.page == *page && c == currency,
                }
            })
            .ok_or(INVALID)
    }

    fn buyer(&self, world: &World, key: Option<&WalletRef>) -> Result<usize> {
        let mut candidates = self.items.iter().enumerate().filter(|(_, a)| {
            a.page == world.player && a.public && matches!(a.value, AttributeValue::Money { .. })
        });
        if let Some(key) = key {
            let i = self.find(key)?;
            return candidates
                .any(|(idx, _)| idx == i)
                .then_some(i)
                .ok_or(INVALID);
        }
        let (i, _) = candidates.next().ok_or(INVALID)?;
        if candidates.next().is_some() {
            return Err(INVALID);
        }
        Ok(i)
    }

    fn change(&mut self, i: usize, delta: i64, note: &str) -> Result<()> {
        let AttributeValue::Money { amount, .. } = &mut self.items[i].value else {
            return Err(INVALID);
        };
        let balance = amount
            .checked_add(delta)
            .filter(|n| *n >= 0)
            .ok_or(INVALID)?;
        *amount = balance;
        self.record(i, delta, balance, note, false);
        Ok(())
    }

    fn pay(
        &mut self,
        from: Option<usize>,
        to: Option<usize>,
        amount: i64,
        note: &str,
    ) -> Result<()> {
        if amount <= 0 || from == to || !valid(note, 80) {
            return Err(INVALID);
        }
        if let (Some(src), Some(dst)) = (from, to) {
            let (
                AttributeValue::Money { currency: a, .. },
                AttributeValue::Money { currency: b, .. },
            ) = (&self.items[src].value, &self.items[dst].value)
            else {
                return Err(INVALID);
            };
            if a != b {
                return Err(INVALID);
            }
        }
        if let Some(src) = from {
            self.change(src, -amount, note)?;
        }
        if let Some(dst) = to {
            self.change(dst, amount, note)?;
        }
        Ok(())
    }

    pub fn settle(
        &mut self,
        world: &World,
        payments: Vec<Payment>,
        purchases: Vec<Purchase>,
        reply: &str,
        run: &super::recurring::Run,
    ) -> Result<()> {
        let mut seen = HashSet::new();
        let mut debits = HashSet::new();
        for p in payments {
            let from = p.from.as_ref().map(|k| self.find(k)).transpose()?;
            let to = p.to.as_ref().map(|k| self.find(k)).transpose()?;
            if p.amount <= 0 {
                return Err(INVALID);
            }
            if from.is_some_and(|i| run.duplicate(i, -p.amount))
                || to.is_some_and(|i| run.duplicate(i, p.amount))
            {
                return Err(StoryError::TimelineMismatch);
            }
            let visible = [from, to]
                .into_iter()
                .flatten()
                .any(|i| self.items[i].public);
            if (visible && (!valid(&p.evidence, 160) || !reply.contains(&p.evidence)))
                || !seen.insert((from, to, p.amount, p.evidence.clone()))
            {
                return Err(INVALID);
            }
            if let Some(i) = from {
                debits.insert((i, p.amount, p.evidence));
            }
            self.pay(from, to, p.amount, &p.note)?;
        }
        for p in purchases {
            let buyer = self.buyer(world, p.wallet.as_ref())?;
            let seller = p.merchant.as_ref().map(|key| self.find(key)).transpose()?;
            if debits.contains(&(buyer, p.total, p.evidence)) {
                return Err(INVALID);
            }
            self.pay(Some(buyer), seller, p.total, &p.title)?;
        }
        Ok(())
    }
}
