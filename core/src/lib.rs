//! Shared story state, gameplay and local persistence.
use serde::{Deserialize, Serialize};

uniffi::setup_scaffolding!();
mod advance;
mod agenda;
mod attributes;
mod avatar;
mod branch;
mod calendar;
mod dice;
mod dreaming;
mod interlude;
mod inventory;
mod journal;
mod memory;
mod mob;
mod people;
mod play;
mod record;
mod relations;
mod secrets;
mod storage;
mod timeline;
mod wiki;
mod world;
pub use advance::*;
pub use attributes::recurring::{PublicSchedule, ScheduleSnapshot};
pub use attributes::{AttributeValue, PublicAttribute, WalletEntry};
pub use avatar::*;
pub use calendar::*;
pub use dice::*;
pub use dreaming::{DreamMode, DreamPlan};
pub use interlude::*;
pub use inventory::{Belonging, Inventory, ItemMemory};
pub use journal::*;
pub use memory::*;
pub use mob::*;
pub use people::SharedMoment;
pub use play::*;
pub use record::*;
pub use relations::*;
pub use storage::*;
pub use timeline::*;
pub use wiki::*;
pub use world::*;

const DISPLAY_TURNS: u32 = 20;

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
    #[error("Invalid world settings")]
    InvalidWorld,
    #[error("This action is unavailable at this stage")]
    WrongStage,
    #[error("Invalid suggestions")]
    InvalidSuggestions,
    #[error("Incomplete or invalid scene record")]
    InvalidRecord,
    #[error("Invalid attribute change")]
    InvalidAttribute,
    #[error("Invalid money transfer")]
    InvalidPayment,
    #[error("Invalid inventory change")]
    InvalidInventory,
    #[error("Inconsistent story time or activity")]
    TimelineMismatch,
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

#[derive(Debug, PartialEq, Eq, uniffi::Record)]
pub struct StorySnapshot {
    pub revision: String,
    pub world_id: Option<String>,
    pub world: Option<World>,
    pub opening: Option<String>,
    pub messages: Vec<StoryMessage>,
    pub turn_count: u32,
}

#[cfg(test)]
mod agenda_tests;
#[cfg(test)]
mod journal_tests;
#[cfg(test)]
mod memory_tests;
#[cfg(test)]
mod people_tests;
#[cfg(test)]
mod record_tests;
#[cfg(test)]
mod tests;
