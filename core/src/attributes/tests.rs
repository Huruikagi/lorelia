use super::*;
use crate::{StorySnapshot, parse_world};
use serde_json::{Value, json};
use std::sync::Arc;

mod conditions_tests;
mod money;
mod recurring_tests;

fn response(ops: Value) -> String {
    format!(
        "宿の鍵を受け取った。\n【記録】\n{}",
        json!({
            "at":"0042-03-31 18:30","summary":"宿に着いた。","entries":[],"rules":[],"attributes":ops
        })
    )
}

fn rows(db: &StoryStore, state: &StorySnapshot) -> Vec<Item> {
    db.current(&state.revision, |db, book| {
        Ok(read(db, book, state.turn_count)?.1)
    })
    .unwrap()
}

fn start() -> (tempfile::TempDir, Arc<StoryStore>, StorySnapshot) {
    let dir = tempfile::tempdir().unwrap();
    let db = StoryStore::open(dir.path().join("test.db").to_str().unwrap().into()).unwrap();
    let world = parse_world(
        r#"{"title":"王都","player":"ミナ","setting":"王都","situation":"夕暮れ",
        "timeline":{"at":"0042-03-31 18:00","rules":[]},"pages":[
        {"title":"ミナ","category":"人物","sections":[{"heading":"来歴","body":"門番"}]},
        {"title":"北門","category":"場所","sections":[{"heading":"歴史","body":"北の砦"}]},
        {"title":"南門","category":"場所","sections":[{"heading":"歴史","body":"南の砦"}]}]}"#
            .into(),
    )
    .unwrap();
    let ops = json!([
        {"op":"create","page":world.player,"name":"所持金","public":true,"value":{"kind":"number","amount":1250,"unit":"G","min":0}},
        {"op":"create","page":world.pages[1].id,"name":"警戒度","public":false,"value":{"kind":"number","amount":72,"min":0,"max":100}},
        {"op":"create","page":world.pages[2].id,"name":"警戒度","public":false,"value":{"kind":"number","amount":20,"min":0,"max":100}},
        {"op":"create","page":WORLD,"name":"衛兵隊","public":true,"value":{"kind":"state","label":"待機中","choices":["待機中","出動中"]}}
    ]);
    let draft = db.new_book(db.snapshot().unwrap().revision, world).unwrap();
    let opening = db.prepare_opening(draft.revision).unwrap();
    assert!(opening.request().instructions.contains("attributes"));
    let state = db.commit_scene(opening, response(ops)).unwrap();
    (dir, db, state)
}

#[test]
fn payments_rewrites_forks_and_restores_use_their_own_path() {
    let (dir, db, state) = start();
    let book = state.world_id.clone().unwrap();
    let initial = rows(&db, &state);
    let saved = db.checkpoint(state.revision, "宿泊前".into()).unwrap();
    let id = db.checkpoints(book.clone()).unwrap()[0].id.clone();
    let turn = db.prepare(saved.revision, "宿代を払う".into()).unwrap();
    let payment = response(json!([
        {"op":"add","id":initial[0].id,"delta":-300},
        {"op":"add","id":initial[1].id,"delta":10},
        {"op":"set","id":initial[3].id,"label":"出動中"}
    ]));
    let paid = db.commit_scene(turn.clone(), payment.clone()).unwrap();
    assert_eq!(
        db.commit_scene(turn, payment.clone()),
        Err(StoryError::Conflict)
    );
    let after = rows(&db, &paid);
    assert!(matches!(
        after[0].value,
        AttributeValue::Number { amount: 950, .. }
    ));
    assert!(matches!(
        after[1].value,
        AttributeValue::Number { amount: 82, .. }
    ));
    assert_eq!(initial[2], after[2]);
    assert!(matches!(&after[3].value, AttributeValue::State { label,.. } if label == "出動中"));
    let shown = db.public_attributes(paid.revision.clone(), 1).unwrap();
    assert_eq!(shown.len(), 2);
    assert_eq!(shown[0].previous.as_ref(), Some(&initial[0].value));
    assert_eq!(shown[1].page_id, None);
    assert_eq!(shown[1].previous.as_ref(), Some(&initial[3].value));
    let rewrite = db.rewrite(paid.revision.clone()).unwrap();
    assert!(
        rewrite.request().input[0]
            .content
            .contains("\"amount\":1250")
    );
    let revised = db.commit_scene(rewrite, payment).unwrap();
    assert_eq!(rows(&db, &revised), after);
    let next = db.prepare(revised.revision, "休む".into()).unwrap();
    let rest = db.commit_scene(next, response(json!([]))).unwrap();
    assert!(
        db.public_attributes(rest.revision.clone(), 2)
            .unwrap()
            .iter()
            .all(|a| !a.changed && a.previous.is_none())
    );
    let fork = db.branch_book(rest.revision, 1, "別の夜".into()).unwrap();
    drop(db);
    let db = StoryStore::open(dir.path().join("test.db").to_str().unwrap().into()).unwrap();
    assert_eq!(rows(&db, &fork), after);
    let source = db.select_book(fork.revision, book, false).unwrap();
    let restored = db.restore(source.revision, id).unwrap();
    assert_eq!(rows(&db, &restored), initial);
    let copy = db
        .select_book(restored.revision, restored.world_id.unwrap(), true)
        .unwrap();
    assert!(rows(&db, &copy).is_empty());
}

#[test]
fn titles_and_deleted_pages_never_redirect_items() {
    let (_dir, db, state) = start();
    let items = rows(&db, &state);
    let mut world = state.world.unwrap();
    world.pages[1].title = "旧北門".into();
    world.pages[2].title = "旧北門".into();
    let renamed = db.save_world(state.revision, world.clone()).unwrap();
    let turn = db.prepare(renamed.revision, "騒ぐ".into()).unwrap();
    let prompt = &turn.request().input[0].content;
    assert!(prompt.contains("\"target\":\"旧北門\"") && prompt.contains(&items[1].id));
    let change = response(json!([{"op":"add","id":items[1].id,"delta":10}]));
    let updated = db.commit_scene(turn, change.clone()).unwrap();
    let after = rows(&db, &updated);
    assert!(matches!(
        after[1].value,
        AttributeValue::Number { amount: 82, .. }
    ));
    assert_eq!(after[2], items[2]);
    let mut world = updated.world.unwrap();
    world.pages[1].id = uuid::Uuid::new_v4().to_string();
    let replaced = db.save_world(updated.revision, world).unwrap();
    let turn = db.prepare(replaced.revision, "もう一度".into()).unwrap();
    assert!(!turn.request().input[0].content.contains(&items[1].id));
    assert_eq!(db.commit_scene(turn.clone(), change), Err(INVALID));
    let next = db.commit_scene(turn, response(json!([]))).unwrap();
    assert!(!rows(&db, &next).contains(&after[1]));
}

#[test]
fn invalid_operations_and_private_echoes_roll_back_the_entire_scene() {
    let (_dir, db, state) = start();
    let original = rows(&db, &state);
    let money = &original[0].id;
    let hidden = &original[1].id;
    let prompt = db.suggest(state.revision.clone()).unwrap();
    assert!(prompt.input[0].content.contains(money));
    let record = db.record_at(state.revision.clone(), 0).unwrap();
    let visible = format!("{prompt:?}{state:?}{record:?}");
    assert!(!visible.contains("警戒度") && !visible.contains(hidden));
    let turn = db
        .prepare(state.revision.clone(), "宿に泊まる".into())
        .unwrap();
    assert!(turn.request().input[0].content.contains(hidden));
    for ops in [
        json!([{"op":"add","id":money,"delta":-1251}]),
        json!([{"op":"add","id":money,"delta":i64::MAX}]),
        json!([{"op":"add","id":money,"delta":-1},{"op":"add","id":hidden,"delta":29}]),
        json!([{"op":"add","id":money,"delta":-1},{"op":"add","id":money,"delta":-1}]),
        json!([{"op":"set","id":original[3].id,"label":"宿泊中"}]),
        json!([{"op":"set","id":money,"label":"待機中"}]),
        json!([{"op":"add","id":"所持金","delta":1}]),
        json!([{"op":"create","page":"ミナ","public":true,"name":"剣","value":{"kind":"number","amount":1}}]),
        json!([{"op":"create","page":original[0].page,"public":true,"name":"所持金","value":{"kind":"number","amount":1}}]),
        json!([{"op":"create","page":WORLD,"public":true,"name":"天気","value":{"kind":"state","choices":["雨","雨"],"label":"雨"}}]),
    ] {
        assert_eq!(db.commit_scene(turn.clone(), response(ops)), Err(INVALID));
    }
    for leak in ["警戒度は72", hidden] {
        assert_eq!(
            db.commit_scene(
                turn.clone(),
                response(json!([])).replace("宿に着いた。", leak)
            ),
            Err(INVALID)
        );
    }
    assert_eq!(db.snapshot().unwrap(), state);
    assert_eq!(rows(&db, &state), original);
}
