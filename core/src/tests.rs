use super::*;

fn open(dir: &tempfile::TempDir) -> Arc<StoryStore> {
    StoryStore::open(dir.path().join("北門.sqlite3").to_str().unwrap().into()).unwrap()
}

#[test]
fn resume_after_reopening_file_and_build_next_input() {
    let dir = tempfile::tempdir().unwrap();
    let first = {
        let db = open(&dir);
        let turn = db
            .prepare(db.snapshot().unwrap().revision, " 待って！ ".into())
            .unwrap();
        db.commit(turn, "門の奥から\n「誰だ？」🌙".into()).unwrap()
    };
    let db = open(&dir);
    assert_eq!(first, db.snapshot().unwrap());
    let turn = db.prepare(first.revision, "私です".into()).unwrap();
    let input = turn.input();
    let pairs: Vec<_> = input
        .iter()
        .map(|m| (m.role.as_str(), m.content.as_str()))
        .collect();
    assert_eq!(
        pairs,
        [
            ("user", "待って！"),
            ("assistant", "門の奥から\n「誰だ？」🌙"),
            ("user", "私です")
        ]
    );
    let second = db.commit(turn, "声が止まった。".into()).unwrap();
    assert_eq!(second.messages.len(), 4);
    drop(db);
    assert_eq!(open(&dir).snapshot().unwrap(), second);
}

#[test]
fn cancelled_or_empty_turn_does_not_advance() {
    let dir = tempfile::tempdir().unwrap();
    let db = open(&dir);
    let before = db.snapshot().unwrap();
    assert!(matches!(
        db.prepare(before.revision.clone(), "　".into()),
        Err(StoryError::Empty)
    ));
    drop(
        db.prepare(before.revision.clone(), "aborted".into())
            .unwrap(),
    );
    let turn = db
        .prepare(before.revision.clone(), "incomplete".into())
        .unwrap();
    assert_eq!(db.commit(turn, "\n".into()), Err(StoryError::Empty));
    assert_eq!(open(&dir).snapshot().unwrap(), before);
}

#[test]
fn duplicate_and_late_reply_cannot_overwrite_a_reset() {
    let dir = tempfile::tempdir().unwrap();
    let db = open(&dir);
    let other = open(&dir);
    let start = db.snapshot().unwrap();
    let turn = db.prepare(start.revision.clone(), "待つ".into()).unwrap();
    let first = other.commit(turn.clone(), "夜になる".into()).unwrap();
    assert_eq!(
        db.commit(turn.clone(), "重複".into()),
        Err(StoryError::Conflict)
    );
    assert_eq!(db.reset(start.revision.clone()), Err(StoryError::Conflict));
    assert_eq!(db.snapshot().unwrap(), first);
    let reset = other.reset(first.revision).unwrap();
    assert!(reset.messages.is_empty());
    assert_ne!(start.revision, reset.revision);
    assert_eq!(db.commit(turn, "遅延".into()), Err(StoryError::Conflict));
    assert!(matches!(
        db.prepare(start.revision, "古い画面".into()),
        Err(StoryError::Conflict)
    ));
    assert_eq!(open(&dir).snapshot().unwrap(), reset);
}

#[test]
fn failed_write_rolls_back_and_allows_retry() {
    let dir = tempfile::tempdir().unwrap();
    let db = open(&dir);
    let before = db.snapshot().unwrap();
    let pending = db.prepare(before.revision.clone(), "北門".into()).unwrap();
    db.lock()
        .unwrap()
        .execute_batch(
            "CREATE TEMP TRIGGER fail AFTER INSERT ON turns BEGIN SELECT RAISE(ABORT,'test'); END;",
        )
        .unwrap();
    assert_eq!(
        db.commit(pending.clone(), "返事".into()),
        Err(StoryError::Storage)
    );
    drop(db);
    let db = open(&dir);
    assert_eq!(db.snapshot().unwrap(), before);
    assert_eq!(db.commit(pending, "返事".into()).unwrap().messages.len(), 2);
}

#[test]
fn limit_survives_relaunch_and_unknown_schema_is_not_overwritten() {
    let dir = tempfile::tempdir().unwrap();
    let db = open(&dir);
    let mut state = db.snapshot().unwrap();
    for _ in 0..state.turn_limit {
        let turn = db.prepare(state.revision, "進む".into()).unwrap();
        state = db.commit(turn, "続く".into()).unwrap();
    }
    assert!(matches!(
        open(&dir).prepare(state.revision.clone(), "超過".into()),
        Err(StoryError::Limit)
    ));
    db.lock()
        .unwrap()
        .execute_batch("PRAGMA user_version=999")
        .unwrap();
    assert!(matches!(
        StoryStore::open(dir.path().join("北門.sqlite3").to_str().unwrap().into()),
        Err(StoryError::Unsupported)
    ));
    assert_eq!(db.snapshot().unwrap(), state);
}
