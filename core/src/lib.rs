//! One local story per database. The platform supplies the account-specific path.
use rusqlite::{Connection, TransactionBehavior, params};
use std::sync::{Arc, Mutex, MutexGuard};
use uuid::Uuid;

uniffi::setup_scaffolding!();

const TURN_LIMIT: u32 = 10;

#[derive(Debug, PartialEq, Eq, thiserror::Error, uniffi::Error)]
pub enum StoryError {
    #[error("Cannot read or write the story")]
    Storage,
    #[error("Unsupported story format")]
    Unsupported,
    #[error("The story changed during generation")]
    Conflict,
    #[error("A turn requires a nonempty input and reply")]
    Empty,
    #[error("Turn limit reached")]
    Limit,
}

impl From<rusqlite::Error> for StoryError {
    fn from(_: rusqlite::Error) -> Self {
        Self::Storage
    }
}

type Result<T> = std::result::Result<T, StoryError>;

#[derive(Clone, Debug, PartialEq, Eq, uniffi::Record)]
pub struct StoryMessage {
    pub role: String,
    pub content: String,
}

#[derive(Debug, PartialEq, Eq, uniffi::Record)]
pub struct StorySnapshot {
    pub revision: String,
    pub messages: Vec<StoryMessage>,
    pub turn_limit: u32,
}

// No write transaction spans an AI request. Dropping this handle cancels the turn.
#[derive(Debug, uniffi::Object)]
pub struct PendingTurn {
    revision: String,
    messages: Vec<StoryMessage>,
}

#[uniffi::export]
impl PendingTurn {
    pub fn input(&self) -> Vec<StoryMessage> {
        self.messages.clone()
    }
}

#[derive(uniffi::Object)]
pub struct StoryStore {
    db: Mutex<Connection>,
}

impl StoryStore {
    fn lock(&self) -> Result<MutexGuard<'_, Connection>> {
        self.db.lock().map_err(|_| StoryError::Storage)
    }

    fn read(db: &Connection) -> Result<StorySnapshot> {
        let id: String = db.query_row("SELECT id FROM story WHERE slot = 1", [], |r| r.get(0))?;
        let mut query = db.prepare("SELECT ordinal, prompt, reply FROM turns ORDER BY ordinal")?;
        let mut rows = query.query([])?;
        let mut messages = Vec::new();
        while let Some(row) = rows.next()? {
            if row.get::<_, i64>(0)? != (messages.len() / 2 + 1) as i64 {
                return Err(StoryError::Storage);
            }
            messages.push(StoryMessage {
                role: "user".into(),
                content: row.get(1)?,
            });
            messages.push(StoryMessage {
                role: "assistant".into(),
                content: row.get(2)?,
            });
        }
        Ok(StorySnapshot {
            revision: format!("{id}:{}", messages.len() / 2),
            messages,
            turn_limit: TURN_LIMIT,
        })
    }
}

#[uniffi::export]
impl StoryStore {
    #[uniffi::constructor]
    pub fn open(path: String) -> Result<Arc<Self>> {
        let mut db = Connection::open(path)?;
        let tx = db.transaction_with_behavior(TransactionBehavior::Immediate)?;
        match tx.query_row("PRAGMA user_version", [], |row| row.get::<_, i64>(0))? {
            0 => {
                tx.execute_batch(
                    "CREATE TABLE story(slot INTEGER PRIMARY KEY CHECK(slot=1), id TEXT NOT NULL);
                     CREATE TABLE turns(
                         ordinal INTEGER PRIMARY KEY CHECK(ordinal>0),
                         prompt TEXT NOT NULL,
                         reply TEXT NOT NULL
                     );
                     PRAGMA user_version = 1;",
                )?;
                tx.execute(
                    "INSERT INTO story VALUES(1, ?1)",
                    [Uuid::new_v4().to_string()],
                )?;
            }
            1 => {}
            _ => return Err(StoryError::Unsupported),
        }
        tx.commit()?;
        Ok(Arc::new(Self { db: Mutex::new(db) }))
    }

    pub fn snapshot(&self) -> Result<StorySnapshot> {
        let mut db = self.lock()?;
        let tx = db.transaction()?;
        let state = Self::read(&tx)?;
        tx.commit()?;
        Ok(state)
    }

    pub fn prepare(&self, revision: String, prompt: String) -> Result<Arc<PendingTurn>> {
        let prompt = prompt.trim();
        if prompt.is_empty() {
            return Err(StoryError::Empty);
        }
        let mut state = self.snapshot()?;
        if state.revision != revision {
            return Err(StoryError::Conflict);
        }
        if state.messages.len() / 2 >= TURN_LIMIT as usize {
            return Err(StoryError::Limit);
        }
        state.messages.push(StoryMessage {
            role: "user".into(),
            content: prompt.into(),
        });
        Ok(Arc::new(PendingTurn {
            revision,
            messages: state.messages,
        }))
    }

    pub fn commit(&self, pending: Arc<PendingTurn>, reply: String) -> Result<StorySnapshot> {
        if reply.trim().is_empty() {
            return Err(StoryError::Empty);
        }
        let mut db = self.lock()?;
        let tx = db.transaction_with_behavior(TransactionBehavior::Immediate)?;
        let current = Self::read(&tx)?;
        if current.revision != pending.revision {
            return Err(StoryError::Conflict);
        }
        let prompt = &pending.messages.last().ok_or(StoryError::Empty)?.content;
        tx.execute(
            "INSERT INTO turns(ordinal, prompt, reply) VALUES(?1, ?2, ?3)",
            params![(current.messages.len() / 2 + 1) as i64, prompt, reply],
        )?;
        let updated = Self::read(&tx)?;
        tx.commit()?;
        Ok(updated)
    }

    pub fn reset(&self, revision: String) -> Result<StorySnapshot> {
        let mut db = self.lock()?;
        let tx = db.transaction_with_behavior(TransactionBehavior::Immediate)?;
        if Self::read(&tx)?.revision != revision {
            return Err(StoryError::Conflict);
        }
        tx.execute("DELETE FROM turns", [])?;
        // A fresh identity invalidates late responses even at the same turn number.
        tx.execute(
            "UPDATE story SET id=?1 WHERE slot=1",
            [Uuid::new_v4().to_string()],
        )?;
        let updated = Self::read(&tx)?;
        tx.commit()?;
        Ok(updated)
    }
}

#[cfg(test)]
mod tests;
