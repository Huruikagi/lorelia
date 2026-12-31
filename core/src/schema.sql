CREATE TABLE books (
    id TEXT PRIMARY KEY NOT NULL,
    initial TEXT NOT NULL,
    world TEXT NOT NULL,
    opening TEXT,
    opening_world TEXT,
    modified INTEGER NOT NULL DEFAULT (unixepoch())
);

CREATE TABLE library (
    slot INTEGER PRIMARY KEY CHECK(slot=1),
    revision TEXT NOT NULL,
    active TEXT REFERENCES books(id) ON DELETE SET NULL
);

CREATE TABLE turns (
    book TEXT NOT NULL REFERENCES books(id) ON DELETE CASCADE,
    ordinal INTEGER NOT NULL CHECK(ordinal>0),
    prompt TEXT NOT NULL,
    reply TEXT NOT NULL,
    context TEXT NOT NULL,
    PRIMARY KEY(book, ordinal)
);

CREATE TABLE checkpoints (
    id TEXT PRIMARY KEY NOT NULL,
    book TEXT NOT NULL REFERENCES books(id) ON DELETE CASCADE,
    name TEXT NOT NULL,
    world TEXT NOT NULL,
    opening TEXT NOT NULL,
    history TEXT NOT NULL,
    frames TEXT NOT NULL,
    turn_count INTEGER NOT NULL,
    preview TEXT NOT NULL,
    modified INTEGER NOT NULL DEFAULT (unixepoch())
);
CREATE INDEX saves_by_book ON checkpoints(book);
PRAGMA user_version = 4;
