use super::*;
use crate::PendingTurn;

const NOW: &str = "0042-03-31 19:00";
const RETRY: StoryError = StoryError::TimelineMismatch;
fn scene(body: &str, fields: Value) -> String {
    let mut record = json!({"at":NOW,"entries":[],"rules":[],"summary":"北門の前。"});
    record
        .as_object_mut()
        .unwrap()
        .extend(fields.as_object().unwrap().clone());
    format!("{body}\n【記録】\n{record}")
}
fn next(db: &StoryStore, s: &StorySnapshot) -> Arc<PendingTurn> {
    db.prepare(s.revision.clone(), "様子を見る".into()).unwrap()
}
fn go(db: &StoryStore, s: &StorySnapshot, fields: Value) -> StorySnapshot {
    db.commit_scene(next(db, s), scene("衛兵が振り返る。", fields))
        .unwrap()
}
fn rule(page: &str, n: i64, repeat: bool) -> Value {
    json!({"op":"watch","key":"north_gate","repeat":repeat,"event":"門に手配書が貼られる",
    "all":[{"kind":"amount","page":page,"item":"警戒度","cmp":"gte","value":n}]})
}
fn register(db: &StoryStore, s: &StorySnapshot, repeat: bool) -> StorySnapshot {
    let page = &s.world.as_ref().unwrap().pages[1].id;
    go(
        db,
        s,
        json!({"conditions":{"edits":[rule(page,80,repeat)]}}),
    )
}
fn change(id: &str, delta: i64) -> Value {
    json!({"attributes":[{"op":"add","id":id,"delta":delta}]})
}
fn fire(db: &StoryStore, p: Arc<PendingTurn>, mut fields: Value) -> StorySnapshot {
    assert_eq!(
        db.commit_scene(p.clone(), scene("衛兵が振り返る。", fields.clone())),
        Err(RETRY)
    );
    assert!(
        p.schedule_correction()
            .unwrap()
            .contains("門に手配書が貼られる")
    );
    assert!(p.keep_scene_changes());
    fields["conditions"] = json!({"fired":[{"key":"north_gate","evidence":"手配書を貼った"}]});
    assert_eq!(
        db.commit_scene(p.clone(), scene("衛兵が振り返る。", fields.clone())),
        Err(RETRY)
    );
    db.commit_scene(p, scene("衛兵が手配書を貼った。", fields))
        .unwrap()
}

#[test]
fn north_gate_uses_identity_and_one_shot_follows_save_rewrite_and_branch() {
    let (_dir, db, s) = start();
    let registered = register(&db, &s, false);
    let ids = rows(&db, &registered);
    let mut w = registered.world.unwrap();
    w.pages[1].title = "門".into();
    w.pages[2].title = "門".into();
    let renamed = db.save_world(registered.revision, w).unwrap();
    let south = go(&db, &renamed, change(&ids[2].id, 60));
    let s = db.checkpoint(south.revision, "直前".into()).unwrap();
    let checkpoint = db.checkpoints(s.world_id.clone().unwrap()).unwrap()[0]
        .id
        .clone();
    let p = next(&db, &s);
    assert!(p.request().input[0].content.contains("north_gate"));
    assert!(!p.request().input[0].content.contains("手配書"));
    let suggestions = db.suggest(s.revision.clone()).unwrap();
    assert!(!format!("{suggestions:?}").contains("north_gate"));
    assert_eq!(
        db.commit_scene(p.clone(), scene("門に手配書が貼られる", json!({}))),
        Err(RETRY)
    );
    let fields = change(&ids[1].id, 10);
    assert_eq!(
        db.commit_scene(p.clone(), scene("騒ぐ", fields.clone())),
        Err(RETRY)
    );
    assert_eq!(db.snapshot().unwrap(), s);
    assert_eq!(db.commit_scene(p, scene("騒ぐ", json!({}))), Err(RETRY));
    let fired = fire(&db, next(&db, &s), fields.clone());
    let rewrite = db.rewrite(fired.revision.clone()).unwrap();
    let again = fire(&db, rewrite, fields);
    let low = go(&db, &again, change(&ids[1].id, -3));
    let high = go(&db, &low, change(&ids[1].id, 1));
    assert!(
        !next(&db, &high).request().input[0]
            .content
            .contains("north_gate")
    );
    let fork = db
        .branch_book(high.revision, s.turn_count, "別の道".into())
        .unwrap();
    let other = fire(&db, next(&db, &fork), change(&ids[1].id, 8));
    let source = db
        .select_book(other.revision, s.world_id.unwrap(), false)
        .unwrap();
    let restored = db.restore(source.revision, checkpoint).unwrap();
    let quiet = go(&db, &restored, json!({}));
    assert!(
        next(&db, &quiet).request().input[0]
            .content
            .contains("north_gate")
    );
    assert_eq!(rows(&db, &quiet)[1].value, ids[1].value);
}

#[test]
fn repeat_rearms_after_leaving_and_cancellation_and_replacement_are_explicit() {
    let (_dir, db, s) = start();
    let s = register(&db, &s, true);
    let a = rows(&db, &s)[1].clone();
    let below = go(&db, &s, change(&a.id, 7));
    let hit = fire(&db, next(&db, &below), change(&a.id, 1));
    let still = go(&db, &hit, change(&a.id, 2));
    let low = go(&db, &still, change(&a.id, -10));
    let hit = fire(&db, next(&db, &low), change(&a.id, 9));
    let edited = go(
        &db,
        &hit,
        json!({"conditions":{"edits":[rule(&a.page,90,true)]}}),
    );
    let stable = go(&db, &edited, change(&a.id, 5));
    let cancelled = go(
        &db,
        &stable,
        json!({"conditions":{"edits":[{"op":"cancel","key":"north_gate"}]}}),
    );
    let high = go(&db, &cancelled, change(&a.id, 8));
    assert!(
        !next(&db, &high).request().input[0]
            .content
            .contains("north_gate")
    );
}

#[test]
fn wrong_page_and_missing_reference_never_bind_by_title() {
    let (_dir, db, s) = start();
    let a = rows(&db, &s);
    let mut bad = rule(&a[1].page, 80, false);
    bad["all"][0]["item"] = json!(a[2].id);
    assert_eq!(
        db.commit_scene(
            next(&db, &s),
            scene("まだ静かだ。", json!({"conditions":{"edits":[bad]}}))
        ),
        Err(RETRY)
    );
    let s = register(&db, &s, false);
    let mut w = s.world.unwrap();
    w.pages[1].id = uuid::Uuid::new_v4().to_string();
    let replaced = db.save_world(s.revision, w).unwrap();
    assert!(
        !next(&db, &replaced).request().input[0]
            .content
            .contains("north_gate")
    );
    go(&db, &replaced, json!({}));
}

#[test]
fn scheduled_crossing_stops_at_first_instant_and_preserves_other_schedules() {
    let (_dir, db, s) = start();
    let page = &s.world.as_ref().unwrap().pages[1].id;
    let s = go(
        &db,
        &s,
        json!({"conditions":{"edits":[rule(page,80,false)]},
        "recurring":[{"op":"schedule","page":page,"public":false,"name":"巡回増員","next":"0042-04-01 00:00","every":1,"unit":"day","action":{"kind":"add","item":"警戒度","delta":5}}]}),
    );
    let p = db
        .prepare(s.revision.clone(), "【42年4月7日 07:00まで】休む".into())
        .unwrap();
    assert!(p.request().input[0].content.contains("0042-04-02 00:00"));
    let future = scene("一週間が過ぎる。", json!({"at":"0042-04-07 07:00"}));
    assert_eq!(db.commit_scene(p.clone(), future), Err(RETRY));
    assert!(!p.keep_scene_changes());
    let hint = p.schedule_correction().unwrap();
    assert!(hint.contains("0042-04-02 00:00") && hint.contains("手配書"));
    let result = db
        .commit_scene(
            p,
            scene(
                "衛兵が手配書を貼った。",
                json!({
                    "at":"0042-04-02 00:00","pause":"手配書を貼った",
                    "conditions":{"fired":[{"key":"north_gate","evidence":"手配書を貼った"}]}
                }),
            ),
        )
        .unwrap();
    assert!(matches!(
        rows(&db, &result)[1].value,
        AttributeValue::Number { amount: 82, .. }
    ));
    assert!(
        db.schedules(result.revision.clone(), result.turn_count)
            .unwrap()
            .results
            .is_empty()
    );
    let after = go(&db, &result, json!({"at":"0042-04-03 00:00"}));
    assert!(matches!(
        rows(&db, &after)[1].value,
        AttributeValue::Number { amount: 87, .. }
    ));
}

#[test]
fn compound_condition_requires_presence_state_and_the_equipped_item() {
    let (_dir, db, s) = start();
    let w = s.world.as_ref().unwrap();
    let page = &w.pages[1].id;
    let setup = json!({"inventory":[{"op":"gain","owner":"@player","name":"指輪","qty":1,"public":true,"note":"拾った","evidence":"拾った"}],
        "conditions":{"edits":[{"op":"watch","key":"ring_test","event":"扉が開く","all":[
            {"kind":"has","page":w.player,"item":"指輪","equipped":true},
            {"kind":"present","page":page},
            {"kind":"state","page":"@world","item":"衛兵隊","is":"出動中"}]}]}});
    let s = db
        .commit_scene(next(&db, &s), scene("指輪を拾った。", setup))
        .unwrap();
    let ring = db.inventory(s.revision.clone(), None).unwrap().items[0]
        .id
        .clone();
    let s = go(
        &db,
        &s,
        json!({"attributes":[{"op":"set","id":rows(&db,&s)[3].id,"label":"出動中"}],"conditions":{"present":[page]}}),
    );
    let p = next(&db, &s);
    let mut fields = json!({"inventory":[{"op":"wear","id":ring,"public":true,"slot":"指","note":"装着","evidence":"はめた"}]});
    assert_eq!(
        db.commit_scene(p.clone(), scene("指輪をはめた。", fields.clone())),
        Err(RETRY)
    );
    assert!(p.schedule_correction().unwrap().contains("扉が開く"));
    assert_eq!(db.snapshot().unwrap(), s);
    fields["conditions"] = json!({"fired":[{"key":"ring_test","evidence":"扉が開く"}]});
    db.commit_scene(p, scene("指輪をはめた。扉が開く。", fields))
        .unwrap();
}
