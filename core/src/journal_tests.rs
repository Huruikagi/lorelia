use super::*;
use serde_json::{Value, json};
use std::sync::Arc;

fn open(dir: &tempfile::TempDir) -> Arc<StoryStore> {
    StoryStore::open(dir.path().join("journal.db").to_str().unwrap().into()).unwrap()
}

fn scene(body: &str, fields: Value) -> String {
    let mut data = json!({"at":"0042-01-01 18:00","summary":"王都にいる","recap":"夕暮れ","rules":[],"entries":[]});
    data.as_object_mut()
        .unwrap()
        .extend(fields.as_object().unwrap().clone());
    format!("{body}\n【記録】\n{data}")
}

fn start(db: &StoryStore, body: &str, fields: Value) -> StorySnapshot {
    let world = parse_world(
        json!({"title":"城","setting":"春","situation":"王都","player":"ミナ",
        "pages":[{"title":"ミナ","category":"人物","sections":[{"heading":"職業","body":"門番"}]}]})
        .to_string(),
    )
    .unwrap();
    let draft = db.new_book(db.snapshot().unwrap().revision, world).unwrap();
    let opening = db.prepare_opening(draft.revision).unwrap();
    db.commit_scene(opening, scene(body, fields)).unwrap()
}

fn step(turn: u32, deadline: &str, status: JournalStatus) -> JournalStep {
    JournalStep {
        thread: "key".into(),
        turn,
        kind: JournalKind::Promise,
        title: "鍵を返す".into(),
        partner: "".into(),
        deadline: deadline.into(),
        note: "自分用の推理".into(),
        status,
    }
}

#[test]
fn player_journal_is_scoped_to_the_saved_path() {
    let dir = tempfile::tempdir().unwrap();
    let db = open(&dir);
    let first = start(&db, "別れ際。\nレナ「また春に、同じ橋で」", json!({}));
    let choices = db.pin_choices(first.revision.clone(), 0).unwrap();
    assert_eq!(choices.len(), 3);
    let mut notebook = StoryJournal {
        pins: vec![choices[2].clone()],
        steps: vec![step(0, "日没", JournalStatus::Open)],
    };
    notebook.pins[0].excerpt = "偽の台詞".into();
    let edited = db
        .save_journal(first.revision.clone(), notebook.clone())
        .unwrap();
    assert_eq!(
        db.save_journal(first.revision, notebook),
        Err(StoryError::Conflict)
    );
    let book = edited.world_id.clone().unwrap();
    let mut state = db.checkpoint(edited.revision, "日没まで".into()).unwrap();
    let slot = db.checkpoints(book.clone()).unwrap()[0].id.clone();
    for _ in 0..25 {
        let pending = db.prepare(state.revision, "歩く".into()).unwrap();
        state = db.commit(pending, "風が吹く。".into()).unwrap();
    }
    let db = open(&dir);
    let pending = db.prepare(state.revision.clone(), "笑う".into()).unwrap();
    let context = &pending.request().input[0].content;
    assert!(context.contains("また春に、同じ橋で"));
    for private in ["偽の台詞", "別れ際", "自分用の推理"] {
        assert!(!context.contains(private));
    }
    let mut notes = db.journal(state.revision.clone()).unwrap();
    assert_eq!(notes.pins[0], choices[2]);
    notes.pins.clear();
    notes.steps.push(step(23, "翌朝", JournalStatus::Open));
    notes.steps.push(step(25, "翌朝", JournalStatus::Resolved));
    let changed = db.save_journal(state.revision, notes).unwrap();
    let next = db.prepare(changed.revision.clone(), "走る".into()).unwrap();
    assert!(!next.request().input[0].content.contains("同じ橋"));
    let copy = db
        .select_book(changed.revision, book.clone(), true)
        .unwrap();
    assert_eq!(
        db.journal(copy.revision.clone()).unwrap(),
        StoryJournal::default()
    );
    let back = db.select_book(copy.revision, book, false).unwrap();
    assert_eq!(db.journal(back.revision.clone()).unwrap().steps.len(), 3);
    let restored = db.restore(back.revision, slot).unwrap();
    let old = db.journal(restored.revision).unwrap();
    assert_eq!(old.steps, vec![step(0, "日没", JournalStatus::Open)]);
    assert_eq!(old.pins, vec![choices[2].clone()]);
}

#[test]
fn pin_limits_and_rewrite_are_atomic() {
    let dir = tempfile::tempdir().unwrap();
    let db = open(&dir);
    let draft = start(&db, "橋で", json!({}));
    let pending = db.prepare(draft.revision, "（本当は怖い）".into()).unwrap();
    let saved = db
        .commit(
            pending,
            format!("書き直す前\n1\n2\n3\n4\n5\n{}", "夜".repeat(500)),
        )
        .unwrap();
    let choices = db.pin_choices(saved.revision.clone(), 1).unwrap();
    assert!(choices.last().unwrap().excerpt.ends_with('…'));
    assert!(choices[1].excerpt.contains("（本当は怖い）"));
    let mut journal = StoryJournal {
        pins: choices,
        steps: vec![step(1, "明日", JournalStatus::Open)],
    };
    assert!(
        db.save_journal(saved.revision.clone(), journal.clone())
            .is_err()
    );
    journal.pins.truncate(6);
    journal.pins[0].turn = 2;
    assert!(
        db.save_journal(saved.revision.clone(), journal.clone())
            .is_err()
    );
    journal.pins[0].turn = 1;
    let saved = db.save_journal(saved.revision, journal.clone()).unwrap();
    let redo = db.rewrite(saved.revision.clone()).unwrap();
    assert!(!redo.request().input[0].content.contains("書き直す前"));
    assert!(db.commit_scene(redo.clone(), "壊れた応答".into()).is_err());
    assert_eq!(db.journal(saved.revision).unwrap(), journal);
    let done = db.commit(redo, "別の場面".into()).unwrap();
    assert_eq!(db.journal(done.revision).unwrap(), StoryJournal::default());
}

#[test]
fn narrator_only_facts_and_partial_disclosure_follow_scenes() {
    let dir = tempfile::tempdir().unwrap();
    let db = open(&dir);
    let facts = json!({"secrets":[
        {"topic":"男/正体","fact":"男は敵国の密偵","tags":["酒場","暗号文"]},
        {"topic":"男/動機","fact":"妹が人質","tags":["酒場","妹"]}]});
    let first = start(&db, "酒場で男に会う。", facts);
    let id = first.world_id.clone().unwrap();
    let frame = db.record_at(first.revision.clone(), 0).unwrap();
    assert!(!serde_json::to_string(&frame).unwrap().contains("密偵"));
    assert!(
        db.history(first.revision.clone(), 0, "人質".into())
            .unwrap()
            .is_empty()
    );
    let mut state = db.checkpoint(first.revision, "発覚前".into()).unwrap();
    let slot = db.checkpoints(id.clone()).unwrap()[0].id.clone();
    for _ in 0..20 {
        let turn = db.prepare(state.revision, "寄り道".into()).unwrap();
        state = db.commit(turn, "散歩した。".into()).unwrap();
    }
    let db = open(&dir);
    let suggest = db.suggest(state.revision.clone()).unwrap();
    assert!(!format!("{suggest:?}").contains("密偵"));
    let turn = db
        .prepare(state.revision.clone(), "暗号文を読む".into())
        .unwrap();
    for fact in ["男は敵国の密偵", "妹が人質"] {
        assert!(turn.request().input[0].content.contains(fact));
    }
    for invalid in [
        json!({"secrets":[{"topic":"男/正体","fact":"男は医者","tags":["男"]}]}),
        json!({"reveals":[{"topic":"男/動機","evidence":"なかった台詞"}]}),
        json!({"summary":"妹が人質"}),
    ] {
        assert_eq!(
            db.commit_scene(turn.clone(), scene("歩く", invalid)),
            Err(StoryError::InvalidRecord)
        );
        assert_eq!(db.snapshot().unwrap(), state);
    }
    let shown = db
        .commit_scene(
            turn,
            scene(
                "男は敵国の密偵だった。",
                json!({
                    "reveals":[{"topic":"男/正体","evidence":"男は敵国の密偵だった"}],
                    "entries":[{"page":"男","category":"人物","heading":"役割","body":"敵国の密偵"}]
                }),
            ),
        )
        .unwrap();
    let next = db.prepare(shown.revision.clone(), "質問".into()).unwrap();
    let view = &next.request().input[0].content;
    assert!(!view.contains("男/正体") && view.contains("妹が人質"));
    assert!(!format!("{:?}", db.suggest(shown.revision.clone()).unwrap()).contains("人質"));
    let redo = db.rewrite(shown.revision.clone()).unwrap();
    assert!(redo.request().input[0].content.contains("男/正体"));
    let copy = db.select_book(shown.revision, id.clone(), true).unwrap();
    assert!(
        !db.prepare_opening(copy.revision.clone())
            .unwrap()
            .request()
            .input[0]
            .content
            .contains("人質")
    );
    let back = db.select_book(copy.revision, id, false).unwrap();
    let load = db.restore(back.revision, slot).unwrap();
    assert!(
        !load
            .world
            .as_ref()
            .unwrap()
            .encode()
            .unwrap()
            .contains("密偵")
    );
    let next = db.prepare(load.revision.clone(), "酒場".into()).unwrap();
    assert!(next.request().input[0].content.contains("男/正体"));
    let rewrite = db.rewrite(load.revision).unwrap();
    assert!(!rewrite.request().input[0].content.contains("人質"));
    let branch = db.commit(rewrite, "別の冒頭".into()).unwrap();
    let request = db.prepare(branch.revision, "酒場".into()).unwrap();
    assert!(!request.request().input[0].content.contains("人質"));
}

#[test]
fn streaming_hides_every_prefix_of_internal_blocks() {
    assert_eq!(visible_scene("本文\n  {\"secrets\":[".into()), "本文");
    for marker in ["【記録】", "【検索】", "【秘密】", "【非公開】"] {
        let raw = format!("{marker}未公開の情報");
        for (i, _) in raw.char_indices() {
            assert_eq!(
                visible_scene(format!("本文\n{}", &raw[..i]).trim_end().to_owned()),
                "本文"
            );
        }
    }
}

#[test]
fn old_facts_can_be_recalled_by_tag_without_exposing_them_in_history() {
    let dir = tempfile::tempdir().unwrap();
    let db = open(&dir);
    let mut state = start(
        &db,
        "遠くに山が見えた。",
        json!({"secrets":[
            {"topic":"村/起源","fact":"山賊が開いた村","tags":["古地図"]}
        ]}),
    );
    for n in 0..13 {
        let turn = db.prepare(state.revision, "先へ進む".into()).unwrap();
        state = db.commit_scene(turn, scene("旅を続ける。", json!({"secrets":[
            {"topic":format!("町{n}/過去"),"fact":format!("第{n}王朝の遺跡"),"tags":["王朝"]}
        ]}))).unwrap();
    }
    let pending = db.prepare(state.revision.clone(), "休憩".into()).unwrap();
    assert!(!pending.request().input[0].content.contains("山賊"));
    let extra = db.lookup(pending, r#"【検索】["古地図"]"#.into()).unwrap();
    assert!(extra.input[0].content.contains("山賊が開いた村"));
    let focused = db
        .prepare(state.revision.clone(), "古地図を開く".into())
        .unwrap();
    assert!(
        focused.request().input[0]
            .content
            .contains("山賊が開いた村")
    );
    assert!(
        db.history(state.revision, 13, "山賊".into())
            .unwrap()
            .is_empty()
    );
}
