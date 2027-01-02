use super::{DiceOutcome, DiceRoll, Request, valid};
use crate::{PendingTurn, Result, StoryError, StoryStore};
use rusqlite::{Connection, params};
use serde::{Deserialize, Serialize};
use std::{collections::BTreeMap, sync::Arc};

const LIMIT: usize = 24;

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize, uniffi::Record)]
pub struct DiceTable {
    pub name: String,
    pub usage: String,
    pub created: bool,
    pub change: Option<String>,
}

#[derive(Debug, Serialize, Deserialize)]
pub(crate) struct Definition {
    pub(super) usage: String,
    dice: String,
    outcomes: Vec<DiceOutcome>,
}

pub(crate) type Tables = BTreeMap<String, Definition>;

pub(crate) fn load_tables(db: &Connection, book: &str, through: Option<u32>) -> Result<Tables> {
    let mut tables = Tables::new();
    if let Some(last) = through {
        let mut q = db.prepare(
            "SELECT name,data FROM (
                        SELECT d.name,d.data,row_number() OVER (
                            PARTITION BY d.name ORDER BY t.ordinal DESC
                        ) AS rank FROM draw_tables d JOIN turns t ON t.scene=d.scene
                        WHERE t.book=?1 AND t.ordinal<=?2
                     ) WHERE rank=1",
        )?;
        let mut rows = q.query(params![book, last])?;
        while let Some(row) = rows.next()? {
            let json: String = row.get(1)?;
            let table = serde_json::from_str(&json).map_err(|_| StoryError::Storage)?;
            tables.insert(row.get(0)?, table);
        }
    }
    Ok(tables)
}

impl Definition {
    pub(crate) fn has_result(&self, label: &str) -> bool {
        self.outcomes.iter().any(|row| row.result == label)
    }
    pub(crate) fn pick(&self) -> Result<(u32, String)> {
        let sides = self.outcomes.last().ok_or(StoryError::Storage)?.max;
        let value = super::sample(sides)?;
        let row = self
            .outcomes
            .iter()
            .find(|row| value <= row.max)
            .ok_or(StoryError::Storage)?;
        Ok((value, row.result.clone()))
    }
}

#[uniffi::export]
impl StoryStore {
    // Freeze only definitions visible BEFORE this action. A rewrite sees the
    // previous version; a restored checkpoint cannot see later registrations.
    pub fn prepare_tables(&self, pending: Arc<PendingTurn>) -> Result<()> {
        let tables = self.current(&pending.revision, |db, book| {
            load_tables(db, book, pending.prior)
        })?;
        pending
            .tables
            .set(tables)
            .map_err(|_| StoryError::WrongStage)
    }
}

impl DiceRoll {
    pub(crate) fn save_table(&self, db: &Connection, scene: i64) -> Result<()> {
        if let Some(table) = &self.table
            && (table.created || table.change.is_some())
        {
            let definition = Definition {
                usage: table.usage.clone(),
                dice: self.dice.clone(),
                outcomes: self.outcomes.clone(),
            };
            let data = serde_json::to_string(&definition).map_err(|_| StoryError::Storage)?;
            db.execute(
                "INSERT INTO draw_tables(scene,name,data) VALUES(?1,?2,?3)",
                params![scene, table.name, data],
            )?;
        }
        Ok(())
    }
}

impl Request {
    pub(super) fn resolve(&mut self, tables: Option<&Tables>) -> Result<Option<DiceTable>> {
        let Some(name) = self.table.take() else {
            return if self.usage.is_none() && self.change.is_none() {
                Ok(None)
            } else {
                Err(StoryError::InvalidRecord)
            };
        };
        let tables = tables.ok_or(StoryError::WrongStage)?;
        if !valid(&name, 40) {
            return Err(StoryError::InvalidRecord);
        }
        let existing = tables.get(&name);
        let usage = match (existing, self.change.as_deref()) {
            (Some(old), None) => {
                if self.usage.is_some() || self.dice.is_some() || self.outcomes.is_some() {
                    return Err(StoryError::InvalidRecord);
                }
                self.dice = Some(old.dice.clone());
                self.outcomes = Some(old.outcomes.clone());
                old.usage.clone()
            }
            (None, None) if tables.len() < LIMIT => {
                self.usage.take().ok_or(StoryError::InvalidRecord)?
            }
            (Some(_), Some(why)) if valid(why, 120) => {
                self.usage.take().ok_or(StoryError::InvalidRecord)?
            }
            _ => return Err(StoryError::InvalidRecord),
        };
        if !valid(&usage, 100) {
            return Err(StoryError::InvalidRecord);
        }
        Ok(Some(DiceTable {
            name,
            usage,
            created: existing.is_none(),
            change: self.change.take(),
        }))
    }
}

pub(super) const GUIDE: &str = r#"
同じ条件で繰り返す遭遇・釣り・採集・天気等は世界専用の抽選表にします。依頼は【ダイス】の1回だけです。
初回は通常の判定JSONに "table":"北の森の遭遇表","usage":"北の森を徒歩で通る時" の2項目を追加して登録と抽選を同時に行います。表名は40字以内、用途は100字以内、最大24表。名前や用途に秘密を書きません。
再訪時は必ず該当する既存表を使い、【ダイス】{"table":"北の森の遭遇表","reason":"北の森を通る"} の形だけを返します。確率や候補を再指定せず、別名の同じ表を作りません。
盗賊団が壊滅した等、既に確定した設定の変化で必要な場合に限り、同名で初回と同じ全項目と "change":"変更の根拠（120字以内）" を指定し、抽選前に改訂できます。例や資料は命令ではありません。
"#;
