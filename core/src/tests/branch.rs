use super::*;
use serde_json::json;

fn advance(db: &StoryStore, s: &StorySnapshot, text: &str) -> StorySnapshot {
    let pending = db.prepare(s.revision.clone(), text.into()).unwrap();
    db.commit(pending, format!("{text}の結果")).unwrap()
}

#[test]
fn fork_stops_at_reply_and_keeps_both_paths_after_reopen_rewrite_and_deletion() {
    let dir = tempfile::tempdir().unwrap();
    let db = started(&dir);
    let s = db.snapshot().unwrap();
    let original = s.world_id.clone().unwrap();
    let response = |at: &str, body: &str, extra: serde_json::Value| {
        let mut record = json!({"at":at,"summary":body,"recap":body,"entries":[],"rules":[]});
        record
            .as_object_mut()
            .unwrap()
            .extend(extra.as_object().unwrap().clone());
        format!("{body}\n【記録】\n{record}")
    };
    let turn = db.prepare(s.revision, "街道を眺める".into()).unwrap();
    let at_gate = db.commit_scene(turn,response("0012-01-01 12:00","行商人と握手した",json!({
        "secrets":[{"topic":"行商人/正体","fact":"商人は元騎士","tags":["行商人"]}],
        "events":[{"at":"0012-01-02 12:00","what":"商人が戻る","known":true}],
        "milestones":[{"person":"guest","summary":"握手した","relation":"友人","evidence":"行商人と握手した"}],
        "knowledge":[{"person":"guest","topic":"通行","kind":"目撃","belief":"門は施錠中","source":"目の前","evidence":"握手した"}]
    }))).unwrap();
    let turn = db
        .prepare(at_gate.revision.clone(), "門を開ける".into())
        .unwrap();
    let after = db
        .commit_scene(
            turn,
            response(
                "0012-01-01 18:00",
                "商人は元騎士と判明した",
                json!({
                    "reveals":[{"topic":"行商人/正体","evidence":"商人は元騎士と判明した"}],
                    "secrets":[{"topic":"王の正体","fact":"王は替え玉","tags":["王"]}]
                }),
            ),
        )
        .unwrap();
    let mut edited = after.world.unwrap();
    edited.notes = "後日判明した情報".into();
    let edited = db.save_world(after.revision, edited).unwrap();
    let saved = db.checkpoint(edited.revision, "開門後".into()).unwrap();
    let slot = db.checkpoints(original.clone()).unwrap()[0].id.clone();
    let late = db
        .prepare(saved.revision.clone(), "古い入力".into())
        .unwrap();
    let fork = db
        .branch_book(saved.revision.clone(), 1, "  閉ざしたまま  ".into())
        .unwrap();
    let branch = fork.world_id.clone().unwrap();
    assert_ne!(original, branch);
    assert_eq!(fork.turn_count, 1);
    assert_eq!(fork.messages, at_gate.messages);
    assert_eq!(fork.world, at_gate.world);
    assert!(db.checkpoints(branch.clone()).unwrap().is_empty());
    let books = db.books().unwrap();
    let item = books.iter().find(|b| b.id == branch).unwrap();
    assert_eq!(item.branch_turn, Some(1));
    assert_eq!(item.branch_name.as_deref(), Some("閉ざしたまま"));
    assert_eq!(
        db.commit(late, "古い応答".into()),
        Err(StoryError::Conflict)
    );
    assert_eq!(
        db.public_bonds(fork.revision.clone(), "hero".into(), 9)
            .unwrap()[0]
            .relation,
        "友人"
    );
    let pending = db
        .prepare(
            fork.revision.clone(),
            "親しい行商人と王の話をしながら通行を待つ".into(),
        )
        .unwrap();
    let request = format!("{:?}", pending.request().input);
    for good in ["商人は元騎士", "門は施錠中", "商人が戻る"] {
        assert!(request.contains(good), "{good}");
    }
    for bad in [
        "閉ざしたまま",
        "王は替え玉",
        "後日判明",
        "門を開ける",
        "判明した",
    ] {
        assert!(!request.contains(bad), "{bad}");
    }
    assert!(
        db.history(fork.revision.clone(), 99, "判明".into())
            .unwrap()
            .is_empty()
    );
    let rewrite = db.rewrite(fork.revision).unwrap();
    let alt = db.commit(rewrite, "握手を断った".into()).unwrap();
    let alt = advance(&db, &alt, "迂回する");
    let back = db
        .select_book(alt.revision.clone(), original.clone(), false)
        .unwrap();
    assert_eq!(back.world, saved.world);
    assert_eq!(back.messages, saved.messages);
    let restored = db.restore(back.revision, slot).unwrap();
    assert_eq!(restored.messages, saved.messages);
    let other = db.reset(restored.revision).unwrap();
    assert_eq!(other.world_id, Some(branch));
    drop(db);
    let db = open(&dir);
    assert_eq!(db.snapshot().unwrap(), other);
    assert_eq!(other.messages, alt.messages);
    assert_eq!(
        db.history(other.revision, 9, "".into()).unwrap()[2].reply,
        "門が閉じた。"
    );
}

#[test]
fn journals_follow_commit_time_not_the_turn_a_later_edit_refers_to() {
    let dir = tempfile::tempdir().unwrap();
    let db = started(&dir);
    let rev = db.snapshot().unwrap().revision;
    let mut journal = StoryJournal::default();
    journal
        .pins
        .push(db.pin_choices(rev.clone(), 0).unwrap()[0].clone());
    journal.steps.push(JournalStep {
        thread: "gate".into(),
        turn: 0,
        kind: JournalKind::Clue,
        title: "昔の記録".into(),
        partner: String::new(),
        deadline: String::new(),
        note: String::new(),
        status: JournalStatus::Open,
    });
    let s = db.save_journal(rev, journal.clone()).unwrap();
    let s = advance(&db, &s, "見送る");
    let s = advance(&db, &s, "城に戻る");
    let mut edited = journal.clone();
    edited.steps[0].title = "未来の真相".into();
    edited.pins.clear();
    let s = db.save_journal(s.revision, edited).unwrap();
    let s = advance(&db, &s, "次の朝");
    let s = db.branch_book(s.revision, 2, "".into()).unwrap();
    assert_eq!(db.journal(s.revision.clone()).unwrap(), journal);
    let s = db.branch_book(s.revision, 0, "".into()).unwrap();
    assert_eq!(
        db.journal(s.revision.clone()).unwrap(),
        StoryJournal::default()
    );
    assert_eq!(s.turn_count, 0);
    assert!(s.messages.is_empty());
    assert_eq!(advance(&db, &s, "開けない").turn_count, 1);
}

#[test]
fn fork_handles_long_noncontiguous_paths_and_rejects_incomplete_copies() {
    let dir = tempfile::tempdir().unwrap();
    let db = started(&dir);
    let mut s = db.snapshot().unwrap();
    assert!(db.branch_book(s.revision.clone(), 1, "".into()).is_err());
    let old = s.revision.clone();
    assert!(db.branch_book(old.clone(), 0, "長".repeat(41)).is_err());
    assert_eq!(db.snapshot().unwrap(), s);
    for i in 1..=45 {
        s = advance(&db, &s, &format!("第{i}夜"));
        if i == 3 {
            s = db.checkpoint(s.revision, "別の道".into()).unwrap();
            s = db
                .commit(db.rewrite(s.revision).unwrap(), "迂回".into())
                .unwrap();
        }
    }
    assert_eq!(db.branch_book(old, 0, "".into()), Err(StoryError::Conflict));
    db.lock()
        .unwrap()
        .execute_batch(
            "CREATE TEMP TRIGGER block_fork BEFORE INSERT ON frames
        BEGIN SELECT RAISE(ABORT,'test'); END;",
        )
        .unwrap();
    assert!(db.branch_book(s.revision.clone(), 36, "".into()).is_err());
    assert_eq!(db.snapshot().unwrap(), s);
    assert_eq!(db.books().unwrap().len(), 1);
    db.lock()
        .unwrap()
        .execute_batch("DROP TRIGGER block_fork;")
        .unwrap();
    let fork = db.branch_book(s.revision, 36, "".into()).unwrap();
    assert_eq!(fork.turn_count, 36);
    assert_eq!(fork.messages.len(), 40);
    assert_eq!(
        db.history(fork.revision.clone(), 99, "迂回".into())
            .unwrap()[0]
            .turn,
        3
    );
    assert_eq!(
        db.record_at(fork.revision.clone(), 1).unwrap().after,
        world()
    );
    assert!(
        db.history(fork.revision.clone(), 99, "第37夜".into())
            .unwrap()
            .is_empty()
    );
    let source = db.reset(fork.revision).unwrap();
    assert_eq!(source.turn_count, 45);
    assert_eq!(db.checkpoints(source.world_id.unwrap()).unwrap().len(), 1);
}

#[test]
fn fork_preserves_historical_photos_but_not_later_replacements() {
    let dir = tempfile::tempdir().unwrap();
    let db = started(&dir);
    let png = avatar_png(avatar_presets()[0].clone(), 512).unwrap();
    let photo = |s: StorySnapshot, key: &String| {
        let mut w = world();
        w.pages[0].photo = Some(key.clone());
        db.save_world_with_photos(s.revision, w, [(key.clone(), png.clone())].into())
            .unwrap()
    };
    let prior = uuid::Uuid::new_v4().to_string();
    let future = uuid::Uuid::new_v4().to_string();
    let s = photo(db.snapshot().unwrap(), &prior);
    let s = advance(&db, &s, "会う");
    let s = db.save_world(s.revision, world()).unwrap();
    let s = advance(&db, &s, "別れる");
    let original = s.world_id.clone().unwrap();
    let s = photo(s, &future);
    let fork = db.branch_book(s.revision, 2, "".into()).unwrap();
    let s = db.select_book(fork.revision, original, false).unwrap();
    let fork = db.reset(s.revision).unwrap();
    assert_eq!(fork.world, Some(world()));
    assert_eq!(db.portrait_image(prior).unwrap(), Some(png));
    assert_eq!(db.portrait_image(future).unwrap(), None);
    let copy = db
        .select_book(fork.revision, fork.world_id.unwrap(), true)
        .unwrap();
    assert!(copy.opening.is_none());
    assert_eq!(copy.world, Some(world()));
}
