//! Shared story state, gameplay and local persistence.
use rusqlite::{Connection, TransactionBehavior, params};
use serde::{Deserialize, Serialize};
use std::sync::{Arc, Mutex, MutexGuard};
use uuid::Uuid;

uniffi::setup_scaffolding!();
mod play;
mod storage;
mod world;
pub use play::*;
pub use storage::*;
pub use world::{Detail, Generation, World, parse_world, plan_world};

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
    #[error("Invalid world settings")]
    InvalidWorld,
    #[error("This action is unavailable at this stage")]
    WrongStage,
    #[error("Invalid suggestions")]
    InvalidSuggestions,
}

impl From<rusqlite::Error> for StoryError {
    fn from(_: rusqlite::Error) -> Self {
        Self::Storage
    }
}

type Result<T> = std::result::Result<T, StoryError>;

#[derive(Clone, Debug, PartialEq, Eq, Serialize, Deserialize, uniffi::Record)]
pub struct StoryMessage {
    pub role: String,
    pub content: String,
}

impl StoryMessage {
    fn user(content: String) -> Self {
        Self {
            role: "user".into(),
            content,
        }
    }
}

#[derive(Debug, PartialEq, Eq, Serialize, Deserialize, uniffi::Record)]
pub struct StorySnapshot {
    pub revision: String,
    pub world_id: Option<String>,
    pub world: Option<World>,
    pub opening: Option<String>,
    pub messages: Vec<StoryMessage>,
    pub turn_limit: u32,
}

#[cfg(test)]
mod tests;
