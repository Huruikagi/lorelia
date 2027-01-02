use super::{
    DISPLAY_TURNS, Result, SceneRecord, StoryError, StoryMessage, StorySnapshot, World, bind_wiki,
};
use rusqlite::{Connection, OptionalExtension, Transaction, TransactionBehavior, params};
use std::collections::HashMap;
use std::sync::{Arc, Mutex, MutexGuard};
use uuid::Uuid;

// Only accept referenced crops, in the same transaction as the edited pages.
// Old keys stay immutable for saved games, rewrites and historical scenes.
fn verify_photos(db: &Connection, world: &World, photos: &HashMap<String, Vec<u8>>) -> Result<()> {
    let mut seen = std::collections::HashSet::new();
    for key in world.pages.iter().filter_map(|p| p.photo.as_ref()) {
        if !seen.insert(key) {
            continue;
        }
        if let Some(bytes) = photos.get(key) {
            if bytes.len() > 2 * 1024 * 1024
                || !bytes.starts_with(b"\x89PNG\r\n\x1a\n")
                || bytes.get(12..24) != Some(b"IHDR\x00\x00\x02\x00\x00\x00\x02\x00")
                || resvg::tiny_skia::Pixmap::decode_png(bytes).is_err()
            {
                return Err(StoryError::InvalidWorld);
            }
            db.execute(
                "INSERT INTO portraits(book,id,png) SELECT active,?1,?2 FROM library",
                params![key, bytes],
            )?;
        } else if !db.query_row(
            "SELECT EXISTS(SELECT 1 FROM portraits JOIN library ON book=active WHERE id=?1)",
            [key],
            |r| r.get::<_, bool>(0),
        )? {
            return Err(StoryError::InvalidWorld);
        }
    }
    Ok(())
}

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
    pub branch_turn: Option<u32>,
    pub branch_name: Option<String>,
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
        let (revision, world_id, data, opening, turn_count) = db.query_row(
            "SELECT revision,active,world,scenes.reply,
            coalesce((SELECT max(ordinal) FROM turns WHERE book=active),0)
            FROM library LEFT JOIN books ON active=books.id
            LEFT JOIN turns ON turns.book=active AND ordinal=0
            LEFT JOIN scenes ON scenes.id=turns.scene",
            [],
            |r| {
                Ok((
                    r.get::<_, String>(0)?,
                    r.get::<_, Option<String>>(1)?,
                    r.get::<_, Option<String>>(2)?,
                    r.get::<_, Option<String>>(3)?,
                    r.get::<_, u32>(4)?,
                ))
            },
        )?;
        let world = data
            .map(World::decode)
            .transpose()
            .map_err(|_| StoryError::Storage)?;
        let start = turn_count.saturating_sub(DISPLAY_TURNS);
        let mut query = db.prepare("SELECT ordinal,prompt,reply FROM turns JOIN scenes ON scenes.id=turns.scene WHERE turns.book=?1 AND ordinal>?2 ORDER BY ordinal")?;
        let mut rows = query.query(params![world_id, start])?;
        let mut messages = Vec::new();
        while let Some(row) = rows.next()? {
            if row.get::<_, i64>(0)? != i64::from(start) + (messages.len() / 2 + 1) as i64 {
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
            turn_count,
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

    fn insert(db: &Connection, world: &World, source: Option<&str>) -> Result<()> {
        let id = uid();
        let data = world.encode()?;
        db.execute(
            "INSERT INTO books(id,initial,world) VALUES(?1,?2,?2)",
            params![id, data],
        )?;
        // Copies own their images even if the source world is later deleted.
        if let Some(source) = source {
            for key in world.pages.iter().filter_map(|p| p.photo.as_ref()) {
                db.execute(
                    "INSERT OR IGNORE INTO portraits(book,id,png)
                     SELECT ?1,id,png FROM portraits WHERE book=?2 AND id=?3",
                    params![id, source, key],
                )?;
            }
        }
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
                branch_turn: row.get(7)?,
                branch_name: row.get(8)?,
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
            0..=5 => {
                if version >= 3 {
                    tx.execute_batch(
                        "DROP TRIGGER IF EXISTS discard_turn;
                        DROP TRIGGER IF EXISTS discard_saved_turn;
                        DROP TABLE IF EXISTS saved_turns; DROP TABLE IF EXISTS frames;
                        DROP TABLE checkpoints; DROP TABLE turns; DROP TABLE IF EXISTS scenes;
                        DROP TABLE library; DROP TABLE books;",
                    )?;
                } else if version != 0 {
                    tx.execute_batch("DROP TABLE turns; DROP TABLE story;")?;
                }
                tx.execute_batch(include_str!("schema.sql"))?;
                tx.execute("INSERT INTO library(slot,revision) VALUES(1,?1)", [uid()])?;
            }
            6 => {}
            _ => return Err(StoryError::Unsupported),
        }
        tx.execute_batch(
            "CREATE TABLE IF NOT EXISTS branches (
                book TEXT PRIMARY KEY REFERENCES books(id) ON DELETE CASCADE,
                ordinal INTEGER NOT NULL, name TEXT NOT NULL
            );
            CREATE TABLE IF NOT EXISTS scene_journals (
                scene INTEGER PRIMARY KEY REFERENCES scenes(id) ON DELETE CASCADE,
                data TEXT NOT NULL
            );
            CREATE TABLE IF NOT EXISTS scene_inventory (
                scene INTEGER PRIMARY KEY REFERENCES scenes(id) ON DELETE CASCADE,
                data TEXT NOT NULL, edits TEXT
            );
            CREATE TABLE IF NOT EXISTS item_memories (
                scene INTEGER NOT NULL REFERENCES scenes(id) ON DELETE CASCADE,
                item TEXT NOT NULL, note TEXT NOT NULL, PRIMARY KEY(item,scene)
            );
            CREATE TABLE IF NOT EXISTS inventory_edits (
                book TEXT PRIMARY KEY REFERENCES books(id) ON DELETE CASCADE, data TEXT NOT NULL
            );
            CREATE TABLE IF NOT EXISTS saved_inventory_edits (
                slot TEXT PRIMARY KEY REFERENCES checkpoints(id) ON DELETE CASCADE, data TEXT NOT NULL
            );
            CREATE TABLE IF NOT EXISTS wallet_entries (
                scene INTEGER NOT NULL REFERENCES scenes(id) ON DELETE CASCADE,
                wallet TEXT NOT NULL, seq INTEGER NOT NULL, note TEXT NOT NULL,
                delta INTEGER NOT NULL, balance INTEGER NOT NULL, opening INTEGER NOT NULL,
                PRIMARY KEY(wallet,scene,seq)
            );
            CREATE INDEX IF NOT EXISTS wallet_scene ON wallet_entries(scene);
            CREATE TABLE IF NOT EXISTS dreams (
                book TEXT PRIMARY KEY REFERENCES books(id) ON DELETE CASCADE, data TEXT NOT NULL
            );
            CREATE TABLE IF NOT EXISTS saved_dreams (
                slot TEXT PRIMARY KEY REFERENCES checkpoints(id) ON DELETE CASCADE, data TEXT NOT NULL
            );
            CREATE TABLE IF NOT EXISTS scene_dreams (
                scene INTEGER PRIMARY KEY REFERENCES scenes(id) ON DELETE CASCADE,
                prior TEXT NOT NULL, data TEXT NOT NULL
            );
            CREATE TABLE IF NOT EXISTS scene_conditions (
                scene INTEGER PRIMARY KEY REFERENCES scenes(id) ON DELETE CASCADE,
                data TEXT NOT NULL
            );
            CREATE TABLE IF NOT EXISTS scene_recurring (
                scene INTEGER PRIMARY KEY REFERENCES scenes(id) ON DELETE CASCADE,
                data TEXT NOT NULL
            );
            CREATE TABLE IF NOT EXISTS scene_attributes (
                scene INTEGER PRIMARY KEY REFERENCES scenes(id) ON DELETE CASCADE,
                data TEXT NOT NULL
            );
            CREATE TABLE IF NOT EXISTS draw_tables (
                scene INTEGER PRIMARY KEY REFERENCES scenes(id) ON DELETE CASCADE,
                name TEXT NOT NULL, data TEXT NOT NULL
            );
            CREATE TABLE IF NOT EXISTS scene_times (
                scene INTEGER PRIMARY KEY REFERENCES scenes(id) ON DELETE CASCADE,
                at TEXT NOT NULL
            );
            CREATE INDEX IF NOT EXISTS scenes_by_time ON scene_times(at);
            CREATE TABLE IF NOT EXISTS agendas (
                scene INTEGER PRIMARY KEY REFERENCES scenes(id) ON DELETE CASCADE,
                data TEXT NOT NULL
            );
            CREATE TABLE IF NOT EXISTS interludes (
                scene INTEGER NOT NULL REFERENCES scenes(id) ON DELETE CASCADE,
                person TEXT NOT NULL, name TEXT NOT NULL, since TEXT NOT NULL, at TEXT NOT NULL,
                report TEXT NOT NULL, body TEXT,
                PRIMARY KEY(scene,person)
            );
            CREATE INDEX IF NOT EXISTS interludes_by_person ON interludes(person,scene);
            CREATE TABLE IF NOT EXISTS knowledge (
                scene INTEGER NOT NULL REFERENCES scenes(id) ON DELETE CASCADE,
                person TEXT NOT NULL, topic TEXT NOT NULL, kind TEXT NOT NULL,
                belief TEXT NOT NULL, source TEXT NOT NULL, place TEXT NOT NULL, at TEXT NOT NULL,
                PRIMARY KEY(scene,person,topic)
            );
            CREATE TABLE IF NOT EXISTS milestones (
                scene INTEGER NOT NULL REFERENCES scenes(id) ON DELETE CASCADE,
                player TEXT NOT NULL, person TEXT NOT NULL, at TEXT NOT NULL,
                summary TEXT NOT NULL, relation TEXT NOT NULL, PRIMARY KEY(scene,person)
            );
            CREATE INDEX IF NOT EXISTS milestones_by_pair ON milestones(player,person);
            CREATE TABLE IF NOT EXISTS journals (
                book TEXT PRIMARY KEY REFERENCES books(id) ON DELETE CASCADE, data TEXT NOT NULL
            );
            CREATE TABLE IF NOT EXISTS saved_journals (
                slot TEXT PRIMARY KEY REFERENCES checkpoints(id) ON DELETE CASCADE, data TEXT NOT NULL
            );
            CREATE TABLE IF NOT EXISTS secrets (
                scene INTEGER NOT NULL REFERENCES scenes(id) ON DELETE CASCADE,
                topic TEXT NOT NULL, fact TEXT NOT NULL, tags TEXT NOT NULL,
                PRIMARY KEY(scene,topic)
            );
            CREATE TABLE IF NOT EXISTS portraits (
            book TEXT NOT NULL REFERENCES books(id) ON DELETE CASCADE,
            id TEXT NOT NULL,
            png BLOB NOT NULL,
            PRIMARY KEY(book,id)
        )",
        )?;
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
                    (SELECT reply FROM turns t JOIN scenes s ON s.id=t.scene WHERE t.book=b.id ORDER BY ordinal DESC LIMIT 1),
                    EXISTS(SELECT 1 FROM turns WHERE book=b.id),
                    coalesce((SELECT max(ordinal) FROM turns WHERE book=b.id),0),modified,
                    f.ordinal,f.name
             FROM books b LEFT JOIN branches f ON f.book=b.id ORDER BY modified DESC,b.rowid DESC",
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
                let world = World::decode(initial)?;
                Self::insert(tx, &world, Some(&id))?;
                verify_photos(tx, &world, &HashMap::new())?;
            } else {
                tx.execute("UPDATE library SET active=?1", [id])?;
            }
            Ok(())
        })
    }

    pub fn new_book(&self, revision: String, world: World) -> Result<StorySnapshot> {
        self.change(&revision, |tx, _| {
            let world = bind_wiki(world);
            Self::insert(tx, &world, None)?;
            verify_photos(tx, &world, &HashMap::new())
        })
    }

    pub fn portrait_image(&self, id: String) -> Result<Option<Vec<u8>>> {
        Ok(self
            .lock()?
            .query_row(
                "SELECT png FROM portraits JOIN library ON book=active WHERE id=?1",
                [id],
                |row| row.get(0),
            )
            .optional()?)
    }

    pub fn save_world(&self, revision: String, world: World) -> Result<StorySnapshot> {
        self.save_world_with_photos(revision, world, HashMap::new())
    }

    pub fn save_world_with_photos(
        &self,
        revision: String,
        world: World,
        photos: HashMap<String, Vec<u8>>,
    ) -> Result<StorySnapshot> {
        let world = bind_wiki(world);
        self.change(&revision, |tx, state| {
            if let Some(id) = &state.world_id {
                crate::dreaming::discard_additions(tx,id)?;
                tx.execute(
                    "UPDATE books SET world=?1,
                     initial=CASE WHEN NOT EXISTS(SELECT 1 FROM turns WHERE book=?2) THEN ?1 ELSE initial END,
                     modified=unixepoch() WHERE id=?2",
                    params![world.encode()?, id],
                )?;
            } else {
                Self::insert(tx, &world, None)?;
            }
            verify_photos(tx,&world,&photos)
        })
    }

    pub fn world_at(&self, revision: String, turn: u32) -> Result<World> {
        Ok(self.record_at(revision, turn)?.before)
    }

    pub fn record_at(&self, revision: String, turn: u32) -> Result<SceneRecord> {
        let db = self.lock()?;
        let data = db
            .query_row(
                "SELECT payload FROM library JOIN turns ON turns.book=active
             JOIN frames ON frames.scene=turns.scene WHERE ordinal=?1 AND revision=?2",
                params![turn, revision],
                |row| row.get::<_, Vec<u8>>(0),
            )
            .optional()?
            .ok_or(StoryError::Conflict)?;
        SceneRecord::decode(&data)
    }

    pub fn checkpoints(&self, book: String) -> Result<Vec<LibraryItem>> {
        self.list(
            "SELECT id,world,name,preview,1,turn_count,modified,NULL,NULL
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
            let preview = state.messages.last().map_or(opening, |m| &m.content);
            let slot = uid();
            tx.execute(
                "INSERT INTO checkpoints(id,book,name,world,turn_count,preview)
                SELECT ?1,id,?2,world,?3,?4 FROM books WHERE id=?5",
                params![slot, name, state.turn_count, preview, state.world_id],
            )?;
            tx.execute(
                "INSERT INTO saved_turns SELECT ?1,ordinal,scene FROM turns WHERE book=?2",
                params![slot, state.world_id],
            )?;
            tx.execute(
                "INSERT INTO saved_journals SELECT ?1,data FROM journals WHERE book=?2",
                params![slot, state.world_id],
            )?;
            tx.execute(
                "INSERT INTO saved_inventory_edits SELECT ?1,data FROM inventory_edits WHERE book=?2",
                params![slot, state.world_id],
            )?;
            tx.execute("INSERT INTO saved_dreams SELECT ?1,data FROM dreams WHERE book=?2",params![slot,state.world_id])?;
            Ok(())
        })
    }

    pub fn restore(&self, revision: String, id: String) -> Result<StorySnapshot> {
        self.change(&revision, |tx, state| {
            let book = state.world_id.as_ref().ok_or(StoryError::WrongStage)?;
            let (world, count): (String, u32) = tx
                .query_row(
                    "SELECT world,turn_count FROM checkpoints WHERE id=?1 AND book=?2",
                    params![id, book],
                    |r| Ok((r.get(0)?, r.get(1)?)),
                )
                .optional()?
                .ok_or(StoryError::Conflict)?;
            tx.execute(
                "UPDATE books SET world=?1,modified=unixepoch() WHERE id=?2",
                params![world, book],
            )?;
            tx.execute("DELETE FROM journals WHERE book=?1", [book])?;
            tx.execute(
                "INSERT INTO journals SELECT ?1,data FROM saved_journals WHERE slot=?2",
                params![book, id],
            )?;
            tx.execute("DELETE FROM inventory_edits WHERE book=?1", [book])?;
            tx.execute("DELETE FROM dreams WHERE book=?1",[book])?;
            tx.execute("INSERT INTO dreams SELECT ?1,data FROM saved_dreams WHERE slot=?2",params![book,id])?;
            tx.execute(
                "INSERT INTO inventory_edits SELECT ?1,data FROM saved_inventory_edits WHERE slot=?2",
                params![book, id],
            )?;
            tx.execute("DELETE FROM turns WHERE book=?1", [book])?;
            let restored = tx.execute(
                "INSERT INTO turns SELECT ?1,ordinal,scene FROM saved_turns WHERE slot=?2",
                params![book, id],
            )?;
            if restored != count as usize + 1 {
                return Err(StoryError::Storage);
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
