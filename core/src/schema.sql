CREATE TABLE books (
    id TEXT PRIMARY KEY NOT NULL,
    initial TEXT NOT NULL,
    world TEXT NOT NULL,
    modified INTEGER NOT NULL DEFAULT (unixepoch())
);

CREATE TABLE library (
    slot INTEGER PRIMARY KEY CHECK(slot=1),
    revision TEXT NOT NULL,
    active TEXT REFERENCES books(id) ON DELETE SET NULL
);

-- Scene text is immutable. The active path and saves hold references to it.
-- Keep the compressed settings off the hot path for text searches.
CREATE TABLE scenes (
    id INTEGER PRIMARY KEY,
    book TEXT NOT NULL REFERENCES books(id) ON DELETE CASCADE,
    prompt TEXT NOT NULL,
    reply TEXT NOT NULL,
    recap TEXT NOT NULL
);
CREATE INDEX scenes_by_book ON scenes(book);
CREATE TABLE frames (
    scene INTEGER PRIMARY KEY REFERENCES scenes(id) ON DELETE CASCADE,
    payload BLOB NOT NULL
);
CREATE TABLE turns (
    book TEXT NOT NULL REFERENCES books(id) ON DELETE CASCADE,
    ordinal INTEGER NOT NULL CHECK(ordinal>=0),
    scene INTEGER NOT NULL UNIQUE REFERENCES scenes(id) ON DELETE CASCADE,
    PRIMARY KEY(book, ordinal)
);

CREATE TABLE checkpoints (
    id TEXT PRIMARY KEY NOT NULL,
    book TEXT NOT NULL REFERENCES books(id) ON DELETE CASCADE,
    name TEXT NOT NULL,
    world TEXT NOT NULL,
    turn_count INTEGER NOT NULL,
    preview TEXT NOT NULL,
    modified INTEGER NOT NULL DEFAULT (unixepoch())
);
CREATE INDEX saves_by_book ON checkpoints(book);
CREATE TABLE saved_turns (
    slot TEXT NOT NULL REFERENCES checkpoints(id) ON DELETE CASCADE,
    ordinal INTEGER NOT NULL,
    scene INTEGER NOT NULL REFERENCES scenes(id) ON DELETE CASCADE,
    PRIMARY KEY(slot, ordinal)
);
CREATE INDEX saved_scene ON saved_turns(scene);

CREATE TRIGGER discard_turn AFTER DELETE ON turns
WHEN NOT EXISTS (SELECT 1 FROM saved_turns WHERE scene=OLD.scene)
BEGIN DELETE FROM scenes WHERE id=OLD.scene; END;

CREATE TRIGGER discard_saved_turn AFTER DELETE ON saved_turns
WHEN NOT EXISTS (SELECT 1 FROM turns WHERE scene=OLD.scene)
 AND NOT EXISTS (SELECT 1 FROM saved_turns WHERE scene=OLD.scene)
BEGIN DELETE FROM scenes WHERE id=OLD.scene; END;

PRAGMA user_version = 6;
