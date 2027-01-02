mod branch;
mod expansion;

use super::*;
use rusqlite::Connection;
use std::sync::Arc;

fn open(dir: &tempfile::TempDir) -> Arc<StoryStore> {
    StoryStore::open(dir.path().join("北門.sqlite3").to_str().unwrap().into()).unwrap()
}

#[test]
fn resume_after_reopening_file_and_build_next_input() {
    let dir = tempfile::tempdir().unwrap();
    let first = {
        let db = started(&dir);
        let turn = db
            .prepare(db.snapshot().unwrap().revision, " 待って！ ".into())
            .unwrap();
        db.commit(turn, "門の奥から\n「誰だ？」🌙".into()).unwrap()
    };
    let db = open(&dir);
    assert_eq!(first, db.snapshot().unwrap());
    let turn = db.prepare(first.revision, "私です".into()).unwrap();
    let input = turn.request().input;
    assert!(input[0].content.contains("見習い"));
    assert_eq!(input[1].content, "門が閉じた。");
    let pairs: Vec<_> = input[2..]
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
    let db = started(&dir);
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
    let db = started(&dir);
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
    let db = started(&dir);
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
fn long_story_survives_relaunch_and_unknown_schema_is_not_overwritten() {
    let dir = tempfile::tempdir().unwrap();
    let db = started(&dir);
    let mut state = db.snapshot().unwrap();
    for _ in 0..32 {
        let turn = db.prepare(state.revision, "進む".into()).unwrap();
        state = db.commit(turn, "続く".into()).unwrap();
    }
    assert_eq!(state.turn_count, 32);
    assert_eq!(state.messages.len(), DISPLAY_TURNS as usize * 2);
    assert_eq!(open(&dir).snapshot().unwrap(), state);
    open(&dir)
        .prepare(state.revision.clone(), "続行".into())
        .unwrap();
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

fn world() -> World {
    World {
        title: "北門の夜".into(),
        setting: "日没で閉門".into(),
        player: "hero".into(),
        pages: [("hero", "見習い"), ("guest", "親しい行商人")]
            .into_iter()
            .map(|(id, title)| WikiPage {
                id: id.into(),
                title: title.into(),
                category: PERSON.into(),
                avatar: vec![],
                short_name: String::new(),
                photo: None,
                sections: vec![WikiSection {
                    heading: "来歴".into(),
                    body: String::new(),
                    links: vec![],
                }],
            })
            .collect(),
        notes: String::new(),
        timeline: Timeline::default(),
        mobs: vec![],
        situation: "日没の北門".into(),
    }
}

fn started(dir: &tempfile::TempDir) -> Arc<StoryStore> {
    let db = open(dir);
    let draft = db
        .save_world(db.snapshot().unwrap().revision, world())
        .unwrap();
    let opening = db.prepare_opening(draft.revision).unwrap();
    db.commit(opening, "門が閉じた。".into()).unwrap();
    db
}

#[test]
fn world_generation_and_revision_do_not_enter_play_history() {
    let dir = tempfile::tempdir().unwrap();
    let db = open(&dir);
    let empty = db.snapshot().unwrap();
    assert!(matches!(
        db.prepare_opening(empty.revision.clone()),
        Err(StoryError::WrongStage)
    ));
    let idea = plan_world("  夜の門  ".into(), None, Detail::Quick, EraMode::Automatic).unwrap();
    assert!(idea.input[0].content.contains("夜の門"));
    let parsed = parse_world(format!("```json\n{}\n```", world().encode().unwrap())).unwrap();
    let draft = db.save_world(empty.revision, parsed.clone()).unwrap();
    let edit = plan_world(
        "設定相談だけの言葉".into(),
        Some(parsed.clone()),
        Detail::Quick,
        EraMode::Automatic,
    )
    .unwrap();
    assert!(edit.input[0].content.contains("親しい行商人"));
    assert_eq!(open(&dir).snapshot().unwrap(), draft);
    assert!(matches!(
        db.prepare(draft.revision.clone(), "行く".into()),
        Err(StoryError::WrongStage)
    ));
    let late = db.prepare_opening(draft.revision.clone()).unwrap();
    let mut changed = parsed.clone();
    changed.pages[1].title = "薬師".into();
    let edited = db.save_world(draft.revision, changed).unwrap();
    assert_eq!(
        db.commit(late, "遅れた冒頭".into()),
        Err(StoryError::Conflict)
    );
    let opening = db.prepare_opening(edited.revision.clone()).unwrap();
    let request = opening.request();
    assert_eq!(request.input.len(), 1);
    assert!(request.input[0].content.contains("薬師"));
    assert!(!request.input[0].content.contains("行商人"));
    assert!(!request.input[0].content.contains("設定相談"));
    assert_eq!(open(&dir).snapshot().unwrap(), edited);
    let played = db.commit(opening.clone(), "夕暮れ。".into()).unwrap();
    assert!(played.messages.is_empty());
    assert_eq!(played.opening.as_deref(), Some("夕暮れ。"));
    assert_eq!(open(&dir).snapshot().unwrap(), played);
    assert_eq!(db.commit(opening, "二重".into()), Err(StoryError::Conflict));
    let revised = db.save_world(played.revision, parsed).unwrap();
    assert_eq!(revised.opening, played.opening);
    let fresh = db.reset(revised.revision).unwrap();
    assert!(fresh.world.is_none() && fresh.opening.is_none());
}

#[test]
fn bad_world_is_rejected_without_replacing_saved_data() {
    assert_eq!(
        plan_world(" ".into(), None, Detail::Quick, EraMode::Automatic).unwrap_err(),
        StoryError::Empty
    );
    for raw in [
        "{}",
        "途中",
        r#"{"title":"題","setting":"舞台","player":"私","cast":[],"situation":"夜"}"#,
    ] {
        assert_eq!(parse_world(raw.into()), Err(StoryError::InvalidWorld));
    }
    let dir = tempfile::tempdir().unwrap();
    let db = open(&dir);
    let draft = db
        .save_world(db.snapshot().unwrap().revision, world())
        .unwrap();
    for title in ["　".into(), "題".repeat(61)] {
        let bad = World { title, ..world() };
        assert_eq!(
            db.save_world(draft.revision.clone(), bad),
            Err(StoryError::InvalidWorld)
        );
    }
    assert_eq!(db.snapshot().unwrap(), draft);
}

#[test]
fn phase_two_file_resets_only_once() {
    let dir = tempfile::tempdir().unwrap();
    Connection::open(dir.path().join("北門.sqlite3")).unwrap().execute_batch(
        "CREATE TABLE story(slot INTEGER PRIMARY KEY, id TEXT NOT NULL, world TEXT, opening TEXT);
         CREATE TABLE turns(ordinal INTEGER PRIMARY KEY, prompt TEXT, reply TEXT);
         INSERT INTO story VALUES(1,'old','{}','冒頭');
         INSERT INTO turns VALUES(1,'旧','履歴');
         PRAGMA user_version = 2;",
    ).unwrap();
    let db = open(&dir);
    assert!(db.books().unwrap().is_empty());
    let blank = db.snapshot().unwrap();
    assert!(blank.world.is_none() && blank.opening.is_none() && blank.messages.is_empty());
    let new = db.new_book(blank.revision, world()).unwrap();
    assert_eq!(open(&dir).snapshot().unwrap(), new);
}

#[test]
fn failed_restore_rolls_back_the_autosave() {
    let dir = tempfile::tempdir().unwrap();
    let db = started(&dir);
    let turn = db
        .prepare(db.snapshot().unwrap().revision, "声をかける".into())
        .unwrap();
    let before = db.commit(turn, "振り向いた".into()).unwrap();
    let saved = db.checkpoint(before.revision, "分岐点".into()).unwrap();
    let slot = db.checkpoints(saved.world_id.unwrap()).unwrap().remove(0);
    let turn = db.prepare(saved.revision, "追う".into()).unwrap();
    let current = db.commit(turn, "見失った".into()).unwrap();
    db.lock()
        .unwrap()
        .execute_batch(
            "CREATE TEMP TRIGGER interrupt_restore BEFORE INSERT ON turns
         BEGIN SELECT RAISE(ABORT,'write failed'); END;",
        )
        .unwrap();
    assert_eq!(
        db.restore(current.revision.clone(), slot.id),
        Err(StoryError::Storage)
    );
    assert_eq!(open(&dir).snapshot().unwrap(), current);
}

#[test]
fn phase_one_file_resets_only_once() {
    let dir = tempfile::tempdir().unwrap();
    Connection::open(dir.path().join("北門.sqlite3"))
        .unwrap()
        .execute_batch(
            "CREATE TABLE story(slot INTEGER PRIMARY KEY, id TEXT NOT NULL);
         CREATE TABLE turns(ordinal INTEGER PRIMARY KEY, prompt TEXT, reply TEXT);
         INSERT INTO story VALUES(1, 'old'); INSERT INTO turns VALUES(1,'旧','履歴');
         PRAGMA user_version = 1;",
        )
        .unwrap();
    let db = open(&dir);
    let clean = db.snapshot().unwrap();
    assert!(clean.world.is_none() && clean.opening.is_none() && clean.messages.is_empty());
    let draft = db.save_world(clean.revision, world()).unwrap();
    assert_eq!(open(&dir).snapshot().unwrap(), draft);
}

#[test]
fn worlds_and_copies_are_isolated_even_on_return() {
    let dir = tempfile::tempdir().unwrap();
    let db = started(&dir);
    let first = db.snapshot().unwrap();
    let id = first.world_id.clone().unwrap();
    let late = db
        .prepare(first.revision.clone(), "声をかける".into())
        .unwrap();
    let edited = db
        .save_world(
            first.revision,
            World {
                notes: "後からの登場人物".into(),
                ..world()
            },
        )
        .unwrap();
    let copy = db.select_book(edited.revision, id.clone(), true).unwrap();
    assert_eq!(copy.world, Some(world()));
    assert!(copy.messages.is_empty() && copy.opening.is_none());
    assert_ne!(copy.world_id, Some(id.clone()));
    let mut swapped = world();
    swapped.player = "guest".into();
    let staged = db.save_world(copy.revision, swapped.clone()).unwrap();
    let new = db
        .new_book(
            staged.revision,
            World {
                title: "古書店".into(),
                ..world()
            },
        )
        .unwrap();
    let store = open(&dir);
    assert_eq!(store.snapshot().unwrap(), new);
    assert_eq!(store.books().unwrap().len(), 3);
    let original = store.select_book(new.revision, id, false).unwrap();
    assert_eq!(original.world, edited.world);
    assert_eq!(original.opening, first.opening);
    assert_eq!(db.commit(late, "遅延".into()), Err(StoryError::Conflict));
    let clone = store
        .select_book(original.revision, copy.world_id.unwrap(), false)
        .unwrap();
    assert_eq!(clone.world, Some(swapped));
    let opening = store.prepare_opening(clone.revision).unwrap().request();
    assert_eq!(opening.input.len(), 1);
    assert!(
        opening.input[0]
            .content
            .contains("あなたの役（player）＝親しい行商人")
    );
    assert!(!opening.input[0].content.contains("後から"));
}

#[test]
fn load_rolls_back_edits_and_secrets_but_keeps_manual_saves() {
    let dir = tempfile::tempdir().unwrap();
    let db = started(&dir);
    let state = db.snapshot().unwrap();
    let id = state.world_id.unwrap();
    let a = db.prepare(state.revision, "待ってくれ".into()).unwrap();
    let before = db.commit(a, "明日、迎えに来るよ".into()).unwrap();
    let saved = db.checkpoint(before.revision, "約束".into()).unwrap();
    let turn = db.prepare(saved.revision, "秘密を明かす".into()).unwrap();
    let after = db.commit(turn, "知っていたよ".into()).unwrap();
    let changed = db
        .save_world(
            after.revision,
            World {
                notes: "仲間".into(),
                ..world()
            },
        )
        .unwrap();
    let latest = db.checkpoint(changed.revision, "翌日".into()).unwrap();
    let saves = db.checkpoints(id.clone()).unwrap();
    assert_eq!(saves.len(), 2);
    assert_eq!(saves[1].turns, 1);
    let other = db.new_book(latest.revision, world()).unwrap();
    assert_eq!(
        db.restore(other.revision.clone(), saves[1].id.clone()),
        Err(StoryError::Conflict)
    );
    let active = db.select_book(other.revision, id.clone(), false).unwrap();
    let late = db
        .prepare(active.revision.clone(), "わかった".into())
        .unwrap();
    let restored = db.restore(active.revision, saves[1].id.clone()).unwrap();
    assert_eq!(db.commit(late, "遅延".into()), Err(StoryError::Conflict));
    assert_eq!(restored.world, before.world);
    assert_eq!(restored.messages, before.messages);
    assert_eq!(open(&dir).snapshot().unwrap(), restored);
    let next = db.prepare(restored.revision, "うなずく".into()).unwrap();
    assert!(!format!("{:?}", next.request()).contains("秘密"));
    let branch = db.commit(next, "笑った".into()).unwrap();
    assert_eq!(db.checkpoints(id.clone()).unwrap().len(), 2);
    let again = db.restore(branch.revision, saves[0].id.clone()).unwrap();
    assert_eq!(again.world, changed.world);
    assert_eq!(again.messages, after.messages);
    let single = db
        .remove_checkpoint(again.revision, saves[0].id.clone())
        .unwrap();
    assert_eq!(db.checkpoints(id.clone()).unwrap().len(), 1);
    let remaining = db.reset(single.revision).unwrap();
    assert_eq!(remaining.world_id, other.world_id);
    assert!(db.checkpoints(id).unwrap().is_empty());
}

#[test]
fn rewrite_replaces_only_the_last_response_after_success() {
    let dir = tempfile::tempdir().unwrap();
    let db = started(&dir);
    let initial = db.snapshot().unwrap();
    let opening = db.rewrite(initial.revision).unwrap();
    assert_eq!(opening.request().input.len(), 1);
    let start = db.commit(opening, "雨の夜".into()).unwrap();
    let turn = db.prepare(start.revision, "行こう".into()).unwrap();
    let first = db.commit(turn, "引き返した".into()).unwrap();
    let pending = db.rewrite(first.revision.clone()).unwrap();
    let input = pending.request().input;
    assert_eq!(input.last().unwrap().content, "行こう");
    assert_eq!(input.len(), 3);
    assert_eq!(
        db.commit(pending.clone(), " ".into()),
        Err(StoryError::Empty)
    );
    assert_eq!(db.snapshot().unwrap(), first);
    let second = db.commit(pending, "出発した".into()).unwrap();
    assert_eq!(second.messages.len(), 2);
    assert_eq!(second.messages[1].content, "出発した");
    assert!(!format!("{:?}", db.suggest(second.revision).unwrap()).contains("引き返した"));
}

#[test]
fn suggestions_are_read_only_and_instructions_are_scoped() {
    let dir = tempfile::tempdir().unwrap();
    let db = started(&dir);
    let state = db.snapshot().unwrap();
    let req = db.suggest(state.revision.clone()).unwrap();
    assert!(req.instructions.contains("候補"));
    assert_eq!(db.snapshot().unwrap(), state);
    assert_eq!(
        parse_suggestions(r#"["尋ねる","断る","断る"]"#.into()).unwrap(),
        ["尋ねる", "断る"]
    );
    assert_eq!(
        parse_suggestions(r#"["尋ねる"," "]"#.into()),
        Err(StoryError::InvalidSuggestions)
    );
    let turn = db.prepare(state.revision, "開ける".into()).unwrap();
    let request = direct_scene(
        turn.request(),
        Acting::PlayerOnly,
        Mismatch::Ask,
        Narration::default(),
        String::new(),
    );
    assert!(request.instructions.contains("一切補わず"));
    assert!(request.instructions.contains("【確認】"));
    let default = direct_scene(
        turn.request(),
        Acting::Natural,
        Mismatch::Describe,
        Narration::default(),
        String::new(),
    );
    assert!(!default.instructions.contains("【確認】"));
    let quick = plan_world("夜".into(), None, Detail::Quick, EraMode::Automatic).unwrap();
    let deep = plan_world("夜".into(), None, Detail::Deep, EraMode::Automatic).unwrap();
    assert_ne!(quick.instructions, deep.instructions);
}

fn sample_wiki() -> World {
    parse_world(r#"{"title":"北門","setting":"王都","player":"ミナ","situation":"夕方",
    "pages":[{"title":"ミナ","category":"人物","sections":[{"heading":"来歴","body":"[[北門]]で働いた。\n\n- [[北門]]を守った。\n- [[不明]]"}]},
    {"title":"北門","category":"場所","sections":[{"heading":"人物","body":"[[ミナ]]"}]}]}"#.into()).unwrap()
}

#[test]
fn wiki_namesakes_renames_and_missing_targets() {
    let mut w = sample_wiki();
    let gate = w.pages[1].id.clone();
    let links = &w.pages[0].sections[0].links;
    assert_eq!(links.len(), 2);
    assert_eq!(links[0].target, gate);
    assert!(links[1].target.is_empty());
    assert_eq!(w.pages[1].sections[0].links[0].target, w.player);
    let mut namesake = w.pages[1].clone();
    namesake.id = "other".into();
    w.pages.push(namesake);
    let mut unbound = w.clone();
    unbound.pages[0].sections[0].links.clear();
    assert!(
        bind_wiki(unbound).pages[0].sections[0].links[0]
            .target
            .is_empty()
    );
    w.pages[1].title = "北大門".into();
    w = bind_wiki(w);
    assert_eq!(w.pages[0].sections[0].links[0].target, gate);
    w.pages.remove(1);
    w = bind_wiki(w);
    assert_eq!(w.pages[0].sections[0].links[0].target, gate);
    assert!(w.pages[0].sections[0].body.contains("\n\n- [[北門]]"));
    w.pages[0].sections[0].body = "北門".into();
    assert!(bind_wiki(w).pages[0].sections[0].links.is_empty());
}

#[test]
fn page_proposals_cannot_replace_other_pages_or_assign_ids() {
    let w = sample_wiki();
    let old = &w.pages[0];
    let draft = r#"{"id":"forged","title":"ミナ・オルド","category":"場所","sections":[{"heading":"来歴","body":"[[北門]]の見習い","links":[{"label":"北門","target":"forged"}]}]}"#;
    let page = parse_page(draft.into(), w.clone(), old.id.clone()).unwrap();
    assert_eq!(page.id, old.id);
    assert_eq!(page.category, PERSON);
    assert_eq!(page.sections[0].links[0].target, w.pages[1].id);
    assert!(parse_revision(format!(r#"{{"pages":[{draft}]}}"#), w.clone()).is_err());
    let edit = parse_revision(r#"{"setting":"港町"}"#.into(), w.clone()).unwrap();
    assert_eq!(edit.pages, w.pages);
    assert_eq!(edit.player, w.player);
    assert_eq!(edit.setting, "港町");
    assert_eq!(old.title, "ミナ");
    assert!(
        plan_page(w.clone(), old.id.clone(), "来歴を詳しく".into())
            .unwrap()
            .input[0]
            .content
            .contains("北門")
    );
}

#[test]
fn wiki_copy_reload_and_history_keep_their_own_context() {
    let dir = tempfile::tempdir().unwrap();
    let db = open(&dir);
    let original = sample_wiki();
    let first = db
        .new_book(db.snapshot().unwrap().revision, original.clone())
        .unwrap();
    let id = first.world_id.unwrap();
    let opening = db.prepare_opening(first.revision).unwrap();
    let start = db.commit(opening, "日没".into()).unwrap();
    let mut edited = original.clone();
    edited.notes = "王都で再会の約束".into();
    edited.pages[1].title = "北大門".into();
    let state = db.save_world(start.revision, edited.clone()).unwrap();
    let turn = db.prepare(state.revision, "走る".into()).unwrap();
    assert!(turn.request().input[0].content.contains("再会の約束"));
    let played = db.commit(turn, "間に合った".into()).unwrap();
    let save = db.checkpoint(played.revision, "再会".into()).unwrap();
    let slot = db.checkpoints(id.clone()).unwrap().remove(0);
    let copy = db.select_book(save.revision, id.clone(), true).unwrap();
    assert_eq!(copy.world, Some(original.clone()));
    assert!(db.world_at(copy.revision.clone(), 0).is_err());
    let back = db.select_book(copy.revision, id, false).unwrap();
    let change = db.save_world(back.revision, world()).unwrap();
    let rewrite = db.rewrite(change.revision).unwrap();
    let next = db.commit(rewrite, "別の結末".into()).unwrap();
    assert_eq!(db.world_at(next.revision.clone(), 1).unwrap(), world());
    let loaded = db.restore(next.revision, slot.id).unwrap();
    assert_eq!(loaded.world, Some(edited.clone()));
    let reopened = open(&dir);
    assert_eq!(
        reopened.world_at(loaded.revision.clone(), 0).unwrap(),
        original
    );
    assert_eq!(
        reopened.world_at(loaded.revision.clone(), 1).unwrap(),
        edited
    );
    assert!(reopened.world_at(loaded.revision, 2).is_err());
}

#[test]
fn wiki_rejects_invalid_roles_and_duplicate_ids() {
    let mut w = sample_wiki();
    w.player = w.pages[1].id.clone();
    assert!(!valid_world(w));
    let mut w = sample_wiki();
    w.pages[1].id = w.pages[0].id.clone();
    assert!(!valid_world(w));
    let mut w = sample_wiki();
    w.pages[0].sections[0].body = "役".repeat(3000);
    assert!(valid_world(w));
    assert!(
        wiki_templates()
            .iter()
            .any(|t| t.category == PERSON && t.headings.contains(&"容姿".to_string()))
    );
}

#[test]
fn older_libraries_reset_once() {
    for version in [3, 4, 5] {
        let dir = tempfile::tempdir().unwrap();
        let db = open(&dir);
        let book = db
            .new_book(db.snapshot().unwrap().revision, world())
            .unwrap();
        let opening = db.prepare_opening(book.revision).unwrap();
        let start = db.commit(opening, "冒頭".into()).unwrap();
        db.checkpoint(start.revision, "旧版".into()).unwrap();
        db.lock()
            .unwrap()
            .pragma_update(None, "user_version", version)
            .unwrap();
        drop(db);
        let db = open(&dir);
        assert!(db.books().unwrap().is_empty());
        let draft = db
            .new_book(db.snapshot().unwrap().revision, sample_wiki())
            .unwrap();
        assert_eq!(open(&dir).snapshot().unwrap(), draft);
    }
}

#[test]
fn portrait_captions_are_optional_local_and_preserved_by_revisions() {
    let plan = plan_world("港".into(), None, Detail::Quick, EraMode::Automatic).unwrap();
    assert!(plan.instructions.contains("short_name"));
    let mut json = serde_json::to_value(world()).unwrap();
    json["pages"][0]["short_name"] = " ルカ ".into();
    json["pages"][1]["short_name"] = "無効\nな名前".into();
    let mut w = parse_world(json.to_string()).unwrap();
    assert_eq!(w.pages[0].short_name, "ルカ");
    assert!(w.pages[1].short_name.is_empty());
    let mut proposed = w.pages[0].clone();
    let id = proposed.id.clone();
    proposed.short_name = "別名".into();
    let response = serde_json::to_string(&proposed).unwrap();
    for caption in ["手動の愛称", ""] {
        w.pages[0].short_name = caption.into();
        assert_eq!(World::decode(w.encode().unwrap()).unwrap(), w);
        let input = plan_page(w.clone(), id.clone(), "追記".into()).unwrap();
        assert!(input.input[0].content.contains("見習い"));
        assert!(!input.input[0].content.contains("手動の愛称"));
        assert!(!input.input[0].content.contains("short_name"));
        assert_eq!(
            parse_page(response.clone(), w.clone(), id.clone()).unwrap(),
            w.pages[0]
        );
        let patch = format!(r#"{{"pages":[{response}]}}"#);
        assert_eq!(parse_revision(patch, w.clone()).unwrap(), w);
    }
    json["pages"][1]["category"] = "場所".into();
    json["pages"][1]["short_name"] = "港".into();
    assert!(
        parse_world(json.to_string()).unwrap().pages[1]
            .short_name
            .is_empty()
    );
    proposed.short_name = "名".repeat(81);
    assert!(!valid_page(proposed));
}

#[test]
fn photos_are_local_only_and_cannot_be_assigned_by_generated_settings() {
    let key = uuid::Uuid::new_v4().to_string();
    let mut w = world();
    w.pages[0].photo = Some(key.clone());
    assert!(!w.context().unwrap().contains(&key));
    assert!(
        !plan_page(w.clone(), "hero".into(), "編集".into())
            .unwrap()
            .input[0]
            .content
            .contains(&key)
    );
    assert!(
        parse_world(w.encode().unwrap()).unwrap().pages[0]
            .photo
            .is_none()
    );
    let mut page = w.pages[0].clone();
    page.photo = Some(uuid::Uuid::new_v4().to_string());
    let response = serde_json::to_string(&page).unwrap();
    assert_eq!(
        parse_page(response, w.clone(), "hero".into())
            .unwrap()
            .photo,
        Some(key)
    );
    page.category = "場所".into();
    assert!(!valid_page(page));
}

#[test]
fn imported_portraits_are_atomic_and_survive_history_and_copy() {
    let dir = tempfile::tempdir().unwrap();
    let db = open(&dir);
    let empty = db.snapshot().unwrap();
    let key = uuid::Uuid::new_v4().to_string();
    let png = avatar_png(avatar_presets()[0].clone(), 512).unwrap();
    let mut original = world();
    original.pages[0].photo = Some(key.clone());
    assert!(
        db.save_world(empty.revision.clone(), original.clone())
            .is_err()
    );
    assert!(
        db.save_world_with_photos(
            empty.revision.clone(),
            original.clone(),
            [(key.clone(), png[..36].to_vec())].into()
        )
        .is_err()
    );
    assert_eq!(db.snapshot().unwrap(), empty);
    let draft = db
        .save_world_with_photos(
            empty.revision,
            original.clone(),
            [(key.clone(), png.clone())].into(),
        )
        .unwrap();
    let id = draft.world_id.unwrap();
    let opening = db.prepare_opening(draft.revision).unwrap();
    assert!(!opening.request().input[0].content.contains(&key));
    let start = db.commit(opening, "開幕".into()).unwrap();
    let saved = db.checkpoint(start.revision, "変更前".into()).unwrap();
    let slot = db.checkpoints(id.clone()).unwrap().remove(0);
    let edited = db.save_world(saved.revision, world()).unwrap();
    drop(db);
    let db = open(&dir);
    assert_eq!(db.world_at(edited.revision.clone(), 0).unwrap(), original);
    assert_eq!(db.portrait_image(key.clone()).unwrap(), Some(png.clone()));
    let restored = db.restore(edited.revision, slot.id).unwrap();
    assert_eq!(restored.world, Some(original.clone()));
    let other = db.new_book(restored.revision, world()).unwrap();
    assert_eq!(db.portrait_image(key.clone()).unwrap(), None);
    let copy = db.select_book(other.revision, id.clone(), true).unwrap();
    assert_eq!(copy.world, Some(original));
    let source = db.select_book(copy.revision, id, false).unwrap();
    let after = db.reset(source.revision).unwrap();
    db.select_book(after.revision, copy.world_id.unwrap(), false)
        .unwrap();
    assert_eq!(db.portrait_image(key).unwrap(), Some(png));
}
