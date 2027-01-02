use super::*;
use serde_json::{Value, json};
use std::sync::Arc;

fn scene(mut ops: Value, attrs: Value) -> String {
    for op in ops.as_array_mut().unwrap() {
        if op["public"].is_null() {
            op["public"] = json!(true);
        }
        if op["public"] == true {
            op["evidence"] = json!("品物を確かめた");
            op["note"] = json!("店で品物を確かめた");
        }
    }
    format!(
        "品物を確かめた。\n【記録】\n{}",
        json!({"at":"0042-03-31 18:30","summary":"王都","entries":[],"rules":[],"inventory":ops,"attributes":attrs})
    )
}

fn start() -> (tempfile::TempDir, Arc<StoryStore>, StorySnapshot) {
    let dir = tempfile::tempdir().unwrap();
    let db = StoryStore::open(dir.path().join("story.db").to_str().unwrap().into()).unwrap();
    let w = crate::parse_world(
        r#"{"title":"王都","player":"ミナ","setting":"王都","situation":"夕暮れ",
    "timeline":{"at":"0042-03-31 18:00","rules":[]},"pages":[
    {"title":"ミナ","category":"人物","sections":[{"heading":"来歴","body":"門番"}]},
    {"title":"リゼ","category":"人物","sections":[{"heading":"来歴","body":"旧友"}]},
    {"title":"髪飾り","category":"道具","sections":[{"heading":"由来","body":"母の形見"}]}]}"#
            .into(),
    )
    .unwrap();
    let draft = db
        .new_book(db.snapshot().unwrap().revision, w.clone())
        .unwrap();
    let pending = db.prepare_opening(draft.revision).unwrap();
    let state=db.commit_scene(pending,scene(json!([
        {"op":"slots","labels":["髪","首"]},
        {"op":"gain","owner":"@player","name":"髪飾り","qty":1},
        {"op":"gain","owner":w.pages[1].id,"name":"密書","qty":1,"public":false,"note":"密使から預かった"}
    ]),json!([{"op":"create","page":w.player,"public":true,"name":"所持金","value":{"kind":"number","unit":"G","amount":100,"min":0}}]))).unwrap();
    (dir, db, state)
}

fn items(db: &StoryStore, s: &StorySnapshot) -> Vec<Belonging> {
    db.inventory(s.revision.clone(), None).unwrap().items
}
fn next(db: &StoryStore, s: &StorySnapshot, ops: Value) -> Result<StorySnapshot> {
    db.commit_scene(
        db.prepare(s.revision.clone(), "進む".into())?,
        scene(ops, json!([])),
    )
}

#[test]
fn purchase_and_consumption_are_atomic() {
    let (_dir, db, start) = start();
    let pending = db.prepare(start.revision.clone(), "買う".into()).unwrap();
    let buy = json!([{"op":"gain","name":"回復薬","qty":3,"price":10,"owner":"@player"}]);
    let cash = |s: &StorySnapshot| {
        db.public_attributes(s.revision.clone(), s.turn_count)
            .unwrap()
            .remove(0)
    };
    let duplicate = json!([{"op":"add","id":cash(&start).id,"delta":-30}]);
    assert_eq!(
        db.commit_scene(pending.clone(), scene(buy.clone(), duplicate)),
        Err(StoryError::InvalidAttribute)
    );
    let mut expensive = buy.clone();
    expensive[0]["price"] = json!(40);
    assert!(next(&db, &start, expensive).is_err());
    assert_eq!(db.snapshot().unwrap(), start);
    let bought = db
        .commit_scene(pending.clone(), scene(buy.clone(), json!([])))
        .unwrap();
    assert_eq!(
        db.commit_scene(pending, scene(buy, json!([]))),
        Err(StoryError::Conflict)
    );
    let potion = &items(&db, &bought)[1];
    assert_eq!(potion.qty, 3);
    assert!(next(&db, &bought, json!([{"op":"use","id":potion.id,"qty":4}])).is_err());
    let used = next(&db, &bought, json!([{"op":"use","id":potion.id,"qty":1}])).unwrap();
    assert_eq!(items(&db, &used)[1].qty, 2);
    assert!(matches!(
        cash(&used).value,
        crate::AttributeValue::Number { amount: 70, .. }
    ));
    let again = db.rewrite(used.revision).unwrap();
    let undone = db.commit_scene(again, scene(json!([]), json!([]))).unwrap();
    assert_eq!(items(&db, &undone)[1].qty, 3);
}

#[test]
fn gift_history_hidden_changes_and_alternate_path() {
    let (_dir, db, start) = start();
    let w = start.world.clone().unwrap();
    let known = items(&db, &start);
    assert_eq!(known.len(), 1);
    let gift = &known[0];
    assert_eq!(gift.tool.as_ref(), Some(&w.pages[2].id));
    let liz = &w.pages[1].id;
    let saved = db.checkpoint(start.revision, "贈る前".into()).unwrap();
    let offer = db
        .prepare(saved.revision.clone(), "渡そうか？".into())
        .unwrap();
    let wrong = scene(json!([{"op":"give","id":gift.id,"owner":liz}]), json!([]))
        .replace("品物を確かめた", "渡そうか？");
    assert_eq!(db.commit_scene(offer, wrong), Err(INVALID));
    assert_eq!(items(&db, &saved)[0].owner, w.player);
    let slot = db.checkpoints(saved.world_id.clone().unwrap()).unwrap()[0]
        .id
        .clone();
    let gave = next(&db, &saved, json!([{"op":"give","id":gift.id,"owner":liz}])).unwrap();
    let received = items(&db, &gave);
    assert_eq!(received[0].owner, *liz);
    let away = next(
        &db,
        &gave,
        json!([{"op":"leave","id":gift.id,"place":"地下の宿","public":false,"note":"隠した"}]),
    )
    .unwrap();
    let suggestions = format!("{:?}", db.suggest(away.revision.clone()).unwrap());
    let actual = &db
        .prepare(away.revision.clone(), "リゼと会う".into())
        .unwrap()
        .request()
        .input[0]
        .content;
    for secret in ["密書", "地下の宿"] {
        assert!(!suggestions.contains(secret));
        assert!(actual.contains(secret));
    }
    assert_eq!(items(&db, &away), received);
    assert!(next(&db, &away, json!([{"op":"wear","id":gift.id,"slot":"髪"}])).is_err());
    let reunion = next(
        &db,
        &away,
        json!([{"op":"carry","id":gift.id},{"op":"wear","id":gift.id,"slot":"髪"}]),
    )
    .unwrap();
    let history = |s: &StorySnapshot| {
        db.item_memories(s.revision.clone(), gift.id.clone(), s.turn_count)
            .unwrap()
            .into_iter()
            .map(|m| m.turn)
            .collect::<Vec<_>>()
    };
    assert_eq!(history(&reunion), [3, 1, 0]);
    let fork = db
        .branch_book(reunion.revision, 1, "別の夜".into())
        .unwrap();
    assert_eq!(history(&fork), [1, 0]);
    let source = db
        .select_book(fork.revision, saved.world_id.unwrap(), false)
        .unwrap();
    let restored = db.restore(source.revision, slot).unwrap();
    assert_eq!(history(&restored), [0]);
    let other = next(
        &db,
        &restored,
        json!([{"op":"wear","id":gift.id,"slot":"髪"}]),
    )
    .unwrap();
    assert_eq!(items(&db, &other)[0].owner, w.player);
    assert_eq!(items(&db, &other)[0].slot, "髪");
}

#[test]
fn offstage_consumption_is_revealed_only_when_seen_again() {
    let (_dir, db, state) = start();
    let id = &items(&db, &state)[0].id;
    let npc = &state.world.as_ref().unwrap().pages[1].id;
    let gave = next(&db, &state, json!([{"op":"give","id":id,"owner":npc}])).unwrap();
    let gone = next(
        &db,
        &gave,
        json!([{"op":"use","id":id,"qty":1,"public":false,"note":"誰も見ていない時に使った"}]),
    )
    .unwrap();
    assert_eq!(items(&db, &gone)[0].qty, 1);
    let heard = next(&db, &gone, json!([{"op":"show","id":id}])).unwrap();
    assert_eq!(items(&db, &heard)[0].qty, 0);
    let memories = db.item_memories(heard.revision, id.clone(), 3).unwrap();
    assert_eq!(
        memories.iter().map(|m| m.turn).collect::<Vec<_>>(),
        [3, 1, 0]
    );
}

#[test]
fn multiple_purchases_and_partial_transfer_keep_distinct_stacks() {
    let (_dir, db, state) = start();
    let npc = &state.world.as_ref().unwrap().pages[1].id;
    let bought = next(
        &db,
        &state,
        json!([
            {"op":"gain","name":"パン","qty":3,"price":10,"owner":"@player"},
            {"op":"gain","name":"りんご","qty":2,"price":5,"owner":"@player"}
        ]),
    )
    .unwrap();
    let bread = &items(&db, &bought)[1].id;
    let shared = next(
        &db,
        &bought,
        json!([{"op":"give","id":bread,"qty":1,"owner":npc}]),
    )
    .unwrap();
    let now = items(&db, &shared);
    assert_eq!(now[1].qty, 2);
    assert_eq!(now[3].qty, 1);
    assert_eq!(&now[3].owner, npc);
    assert_ne!(now[1].id, now[3].id);
    let wallet = db.public_attributes(shared.revision, 2).unwrap();
    assert!(matches!(
        wallet[0].value,
        crate::AttributeValue::Number { amount: 60, .. }
    ));
}

#[test]
fn corrections_survive_save_and_rewrite_without_altering_history() {
    let (_dir, db, start) = start();
    let mut gift = items(&db, &start).remove(0);
    gift.slot = "髪".into();
    let fixed = db.correct_item(start.revision, gift.clone()).unwrap();
    assert!(
        db.inventory(fixed.revision.clone(), Some(0)).unwrap().items[0]
            .slot
            .is_empty()
    );
    let saved = db.checkpoint(fixed.revision, "修正後".into()).unwrap();
    let slot = db.checkpoints(saved.world_id.clone().unwrap()).unwrap()[0]
        .id
        .clone();
    let leave = json!([{"op":"leave","id":gift.id,"place":"宿の棚"}]);
    let placed = next(&db, &saved, leave).unwrap();
    assert_eq!(items(&db, &placed)[0].place, "宿の棚");
    let rewrite = db.rewrite(placed.revision).unwrap();
    assert!(
        rewrite.request().input[0]
            .content
            .contains("\"slot\":\"髪\"")
    );
    let broken = db
        .commit_scene(
            rewrite,
            scene(json!([{"op":"break","id":gift.id}]), json!([])),
        )
        .unwrap();
    assert!(items(&db, &broken)[0].broken);
    assert_eq!(items(&db, &broken)[0].slot, "髪");
    let restored = db.restore(broken.revision, slot).unwrap();
    assert_eq!(items(&db, &restored)[0], gift);
}
