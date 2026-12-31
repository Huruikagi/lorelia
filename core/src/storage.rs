use super::{
    Result, SceneRecord, StoryError, StoryMessage, StorySnapshot, TURN_LIMIT, World, bind_wiki,
};
use rusqlite::{Connection, OptionalExtension, Transaction, TransactionBehavior, params};
use std::sync::{Arc, Mutex, MutexGuard};
use uuid::Uuid;

fn uid() -> String {
    Uuid::new_v4().to_string()
}

#[derive(Debug, uniffi::Record)]
pub struct LibraryItem {
    pub id: String,
    pub title: String,
    pub player: String,
    pub preview: String,
    pub started: bool,
    pub turns: u32,
    pub modified: i64,
}

#[derive(uniffi::Object)]
pub struct StoryStore {
    db: Mutex<Connection>,
}

impl StoryStore {
    pub(crate) fn lock(&self) -> Result<MutexGuard<'_, Connection>> {
        self.db.lock().map_err(|_| StoryError::Storage)
    }

    fn read(db: &Connection) -> Result<StorySnapshot> {
        let (revision, world_id, data, opening) = db.query_row(
            "SELECT revision,active,world,opening FROM library LEFT JOIN books ON active=books.id",
            [],
            |r| {
                Ok((
                    r.get::<_, String>(0)?,
                    r.get::<_, Option<String>>(1)?,
                    r.get::<_, Option<String>>(2)?,
                    r.get::<_, Option<String>>(3)?,
                ))
            },
        )?;
        let world = data
            .map(World::decode)
            .transpose()
            .map_err(|_| StoryError::Storage)?;
        let mut query =
            db.prepare("SELECT ordinal,prompt,reply FROM turns WHERE book=?1 ORDER BY ordinal")?;
        let mut rows = query.query([&world_id])?;
        let mut messages = Vec::new();
        while let Some(row) = rows.next()? {
            if row.get::<_, i64>(0)? != (messages.len() / 2 + 1) as i64 {
                return Err(StoryError::Storage);
            }
            messages.push(StoryMessage::user(row.get(1)?));
            messages.push(StoryMessage {
                role: "assistant".into(),
                content: row.get(2)?,
            });
        }
        Ok(StorySnapshot {
            world_id,
            revision,
            world,
            opening,
            messages,
            turn_limit: TURN_LIMIT,
        })
    }

    // The stable book ID scopes all data. A fresh revision invalidates pending
    // responses even when switching away and back, or loading the same turn.
    pub(crate) fn change(
        &self,
        revision: &str,
        update: impl FnOnce(&Transaction, &StorySnapshot) -> Result<()>,
    ) -> Result<StorySnapshot> {
        let mut db = self.lock()?;
        let tx = db.transaction_with_behavior(TransactionBehavior::Immediate)?;
        let current = Self::read(&tx)?;
        if current.revision != revision {
            return Err(StoryError::Conflict);
        }
        update(&tx, &current)?;
        tx.execute("UPDATE library SET revision=?1", [uid()])?;
        let state = Self::read(&tx)?;
        tx.commit()?;
        Ok(state)
    }

    fn insert(db: &Connection, world: &World) -> Result<()> {
        let id = uid();
        let data = world.encode()?;
        db.execute(
            "INSERT INTO books(id,initial,world) VALUES(?1,?2,?2)",
            params![id, data],
        )?;
        db.execute("UPDATE library SET active=?1", [id])?;
        Ok(())
    }

    fn list(&self, sql: &str, key: Option<String>) -> Result<Vec<LibraryItem>> {
        let db = self.lock()?;
        let mut query = db.prepare(sql)?;
        let mut rows = query.query(rusqlite::params_from_iter(key))?;
        let mut items = vec![];
        while let Some(row) = rows.next()? {
            let world = World::decode(row.get(1)?)?;
            let player = world.player_name()?.to_owned();
            items.push(LibraryItem {
                id: row.get(0)?,
                title: row.get::<_, Option<String>>(2)?.unwrap_or(world.title),
                player,
                preview: row
                    .get::<_, Option<String>>(3)?
                    .unwrap_or(world.situation)
                    .chars()
                    .take(90)
                    .collect(),
                started: row.get(4)?,
                turns: row.get(5)?,
                modified: row.get(6)?,
            })
        }
        Ok(items)
    }
}

#[uniffi::export]
impl StoryStore {
    #[uniffi::constructor]
    pub fn open(path: String) -> Result<Arc<Self>> {
        let mut db = Connection::open(path)?;
        db.execute_batch("PRAGMA foreign_keys = ON;")?;
        let tx = db.transaction_with_behavior(TransactionBehavior::Immediate)?;
        let version = tx.query_row("PRAGMA user_version", [], |row| row.get::<_, i64>(0))?;
        match version {
            0..=4 => {
                if version >= 3 {
                    tx.execute_batch("DROP TABLE checkpoints; DROP TABLE turns; DROP TABLE library; DROP TABLE books;")?;
                } else if version != 0 {
                    tx.execute_batch("DROP TABLE turns; DROP TABLE story;")?;
                }
                tx.execute_batch(include_str!("schema.sql"))?;
                tx.execute("INSERT INTO library(slot,revision) VALUES(1,?1)", [uid()])?;
            }
            5 => {}
            _ => return Err(StoryError::Unsupported),
        }
        tx.commit()?;
        Ok(Arc::new(Self { db: Mutex::new(db) }))
    }

    pub fn snapshot(&self) -> Result<StorySnapshot> {
        let mut db = self.lock()?;
        let tx = db.transaction()?;
        let result = Self::read(&tx)?;
        tx.commit()?;
        Ok(result)
    }

    pub fn books(&self) -> Result<Vec<LibraryItem>> {
        self.list(
            "SELECT id,world,NULL,
                    coalesce((SELECT reply FROM turns WHERE book=b.id
                              ORDER BY ordinal DESC LIMIT 1),opening),
                    opening IS NOT NULL,(SELECT count(*) FROM turns WHERE book=b.id),modified
             FROM books b ORDER BY modified DESC,rowid DESC",
            None,
        )
    }

    pub fn select_book(
        &self,
        revision: String,
        id: String,
        duplicate: bool,
    ) -> Result<StorySnapshot> {
        self.change(&revision, |tx, _| {
            let initial: String = tx
                .query_row("SELECT initial FROM books WHERE id=?1", [&id], |r| r.get(0))
                .optional()?
                .ok_or(StoryError::Conflict)?;
            if duplicate {
                Self::insert(tx, &World::decode(initial)?)?;
            } else {
                tx.execute("UPDATE library SET active=?1", [id])?;
            }
            Ok(())
        })
    }

    pub fn new_book(&self, revision: String, world: World) -> Result<StorySnapshot> {
        self.change(&revision, |tx, _| Self::insert(tx, &bind_wiki(world)))
    }

    pub fn save_world(&self, revision: String, world: World) -> Result<StorySnapshot> {
        let world = bind_wiki(world);
        self.change(&revision, |tx, state| {
            if let Some(id) = &state.world_id {
                tx.execute(
                    "UPDATE books SET world=?1,
                     initial=CASE WHEN opening IS NULL THEN ?1 ELSE initial END,
                     modified=unixepoch() WHERE id=?2",
                    params![world.encode()?, id],
                )?;
            } else {
                Self::insert(tx, &world)?;
            }
            Ok(())
        })
    }

    pub fn world_at(&self, revision: String, turn: u32) -> Result<World> {
        Ok(self.record_at(revision, turn)?.before)
    }

    pub fn record_at(&self, revision: String, turn: u32) -> Result<SceneRecord> {
        let db = self.lock()?;
        let data = db
            .query_row(
                "SELECT CASE WHEN ?1=0 THEN opening_world ELSE context END
             FROM library JOIN books ON active=books.id
             LEFT JOIN turns ON turns.book=active AND ordinal=?1
             WHERE revision=?2",
                params![turn, revision],
                |row| row.get::<_, Option<String>>(0),
            )
            .optional()?
            .flatten()
            .ok_or(StoryError::Conflict)?;
        serde_json::from_str(&data).map_err(|_| StoryError::Storage)
    }

    pub fn checkpoints(&self, book: String) -> Result<Vec<LibraryItem>> {
        self.list(
            "SELECT id,world,name,preview,1,turn_count,modified
             FROM checkpoints WHERE book=?1 ORDER BY rowid DESC",
            Some(book),
        )
    }

    pub fn checkpoint(&self, revision: String, name: String) -> Result<StorySnapshot> {
        self.change(&revision, |tx, state| {
            let opening = state.opening.as_ref().ok_or(StoryError::WrongStage)?;
            let name = name.trim();
            if name.is_empty() {
                return Err(StoryError::Empty);
            }
            let data = serde_json::to_string(&state.messages).map_err(|_| StoryError::Storage)?;
            let mut query = tx.prepare(
                "SELECT opening_world AS frame,0 AS n FROM books WHERE id=?1
                 UNION ALL SELECT context,ordinal FROM turns WHERE book=?1 ORDER BY n"
            )?;
            let frames = query.query_map([&state.world_id], |row| row.get::<_, String>(0))?
                .collect::<rusqlite::Result<Vec<_>>>()?;
            let frames = serde_json::to_string(&frames).map_err(|_| StoryError::Storage)?;
            let preview = state.messages.last().map_or(opening, |m| &m.content);
            tx.execute(
                "INSERT INTO checkpoints(id,book,name,world,opening,history,turn_count,preview,frames)
                SELECT ?1,id,?2,world,opening,?3,?4,?5,?7 FROM books WHERE id=?6",
                params![
                    uid(),
                    name,
                    data,
                    (state.messages.len() / 2) as i64,
                    preview,
                    state.world_id, frames
                ],
            )?;
            Ok(())
        })
    }

    pub fn restore(&self, revision: String, id: String) -> Result<StorySnapshot> {
        self.change(&revision, |tx, state| {
            let book = state.world_id.as_ref().ok_or(StoryError::WrongStage)?;
            let (world, opening, data, frames): (String, String, String, String) = tx
                .query_row(
                    "SELECT world,opening,history,frames FROM checkpoints WHERE id=?1 AND book=?2",
                    params![id, book],
                    |r| Ok((r.get(0)?, r.get(1)?, r.get(2)?, r.get(3)?)),
                )
                .optional()?
                .ok_or(StoryError::Conflict)?;
            let messages: Vec<StoryMessage> =
                serde_json::from_str(&data).map_err(|_| StoryError::Storage)?;
            let (turns, remainder) = messages.as_chunks::<2>();
            let frames:Vec<String>=serde_json::from_str(&frames).map_err(|_|StoryError::Storage)?;
            if !remainder.is_empty() || frames.len()!=turns.len()+1 {
                return Err(StoryError::Storage);
            }
            tx.execute(
                "UPDATE books SET world=?1,opening=?2,opening_world=?4,modified=unixepoch() WHERE id=?3",
                params![world, opening, book, frames[0]],
            )?;
            tx.execute("DELETE FROM turns WHERE book=?1", [book])?;
            for (i, [prompt, reply]) in turns.iter().enumerate() {
                if prompt.role != "user" || reply.role != "assistant" {
                    return Err(StoryError::Storage);
                }
                tx.execute(
                    "INSERT INTO turns VALUES(?1,?2,?3,?4,?5)",
                    params![book, i as i64 + 1, prompt.content, reply.content, frames[i+1]],
                )?;
            }
            Ok(())
        })
    }

    pub fn remove_checkpoint(&self, revision: String, id: String) -> Result<StorySnapshot> {
        self.change(&revision, |tx, state| {
            if tx.execute(
                "DELETE FROM checkpoints WHERE id=?1 AND book=?2",
                params![id, state.world_id],
            )? != 1
            {
                return Err(StoryError::Conflict);
            }
            Ok(())
        })
    }

    pub fn reset(&self, revision: String) -> Result<StorySnapshot> {
        self.change(&revision, |tx, state| {
            tx.execute("DELETE FROM books WHERE id=?1", [&state.world_id])?;
            tx.execute(
                "UPDATE library SET active=(
                    SELECT id FROM books ORDER BY modified DESC,rowid DESC LIMIT 1
                )",
                [],
            )?;
            Ok(())
        })
    }
}
