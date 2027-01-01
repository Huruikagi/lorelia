use super::*;
use serde_json::{Value, json};
use std::sync::Arc;

const BEFORE: &str = "0318-03-30 21:00";
const DUE: &str = "0318-04-02 21:00";
const LATER: &str = "0318-04-03 07:00";
const RAID: &str = "黒衣の追っ手が宿を訪ねる";

fn open(dir: &tempfile::TempDir) -> Arc<StoryStore> {
    StoryStore::open(dir.path().join("clock.db").to_str().unwrap().into()).unwrap()
}
fn scene(at: &str, body: &str, fields: Value) -> String {
    let mut record = json!({"at":at,"summary":"旅の途中","entries":[],"rules":[]});
    record
        .as_object_mut()
        .unwrap()
        .extend(fields.as_object().unwrap().clone());
    format!("{body}\n【記録】\n{record}")
}
fn start(db: &StoryStore, fields: Value) -> StorySnapshot {
    let pages:Vec<_>=["ユキ","リゼ","門番"].iter().map(|name|
        json!({"title":name,"category":"人物","sections":[{"heading":"出身","body":"王都"}]})).collect();
    let world = parse_world(
        json!({"title":"旅","setting":"春","player":"ユキ","situation":"宿","pages":pages})
            .to_string(),
    )
    .unwrap();
    let state = db.new_book(db.snapshot().unwrap().revision, world).unwrap();
    db.commit_scene(
        db.prepare_opening(state.revision).unwrap(),
        scene(BEFORE, "リゼが地図を受け取って出発した。", fields),
    )
    .unwrap()
}
fn next(db: &StoryStore, state: &StorySnapshot) -> Arc<PendingTurn> {
    db.prepare(state.revision.clone(), "一週間休む".into())
        .unwrap()
}
fn context(db: &StoryStore, state: &StorySnapshot) -> String {
    next(db, state).request().input[0].content.clone()
}
#[test]
fn due_minute_stop_and_rewind_use_the_saved_path() {
    let dir = tempfile::tempdir().unwrap();
    let db = open(&dir);
    let s = start(
        &db,
        json!({"events":[{"at":DUE,"what":RAID,"place":"旧宿","who":["部隊"]}]}),
    );
    assert!(
        !db.rewrite(s.revision.clone()).unwrap().request().input[0]
            .content
            .contains(RAID)
    );
    let s = db.checkpoint(s.revision, "宿".into()).unwrap();
    let save = db.checkpoints(s.world_id.clone().unwrap()).unwrap()[0]
        .id
        .clone();
    let hit = json!({"happened":[{"id":1,"evidence":"扉を叩く","stop":true}]});
    let turn = next(&db, &s);
    let minute = "0318-04-02 20:59";
    for bad in [
        scene(minute, "扉を叩く", hit.clone()),
        scene(LATER, "眠った", json!({})),
        scene(LATER, "扉を叩く", hit.clone()),
        scene(DUE, "眠った", hit.clone()),
        scene(minute, "眠った", json!({"summary":RAID})),
        scene(minute, "眠った", json!({"cancel":[9]})),
    ] {
        assert_eq!(
            db.commit_scene(turn.clone(), bad).unwrap_err(),
            StoryError::TimelineMismatch
        );
        assert_eq!(db.snapshot().unwrap(), s);
    }
    let s = db
        .commit_scene(turn, scene(minute, "風が吹く。", json!({})))
        .unwrap();
    let db = open(&dir);
    assert!(context(&db, &s).contains(RAID));
    assert!(!format!("{:?}", db.suggest(s.revision.clone()).unwrap()).contains(RAID));
    assert!(
        db.history(s.revision.clone(), 1, RAID.into())
            .unwrap()
            .is_empty()
    );
    assert!(!format!("{:?}", db.record_at(s.revision.clone(), 0).unwrap()).contains(RAID));
    let s = db
        .commit_scene(next(&db, &s), scene(DUE, "誰かが扉を叩く。", hit.clone()))
        .unwrap();
    assert!(!context(&db, &s).contains(RAID));
    assert!(
        db.commit_scene(next(&db, &s), scene(DUE, "扉を叩く", hit))
            .is_err()
    );
    let redo = db.rewrite(s.revision.clone()).unwrap();
    assert!(redo.request().input[0].content.contains(RAID));
    assert!(db.commit_scene(redo, "中断".into()).is_err());
    assert_eq!(s, db.snapshot().unwrap());
    let s = db.restore(s.revision, save).unwrap();
    assert!(context(&db, &s).contains(RAID));
    let hidden = "旧宿では空の部屋が荒らされた";
    let s = db
        .commit_scene(
            next(&db, &s),
            scene(
                LATER,
                "別の宿で目を覚ます。",
                json!({"happened":[{"id":1,"hidden":hidden}]}),
            ),
        )
        .unwrap();
    let ctx = context(&db, &s);
    assert!(!ctx.contains(RAID) && ctx.contains(hidden) && ctx.contains("予約1/0318-04-02"));
    assert!(!format!("{:?}", db.suggest(s.revision.clone()).unwrap()).contains(hidden));
    let s = db
        .commit_scene(
            next(&db, &s),
            scene(
                LATER,
                "旧宿から被害の報せが届いた。",
                json!({"reveals":[{"topic":format!("予約1/{DUE}"),"evidence":"被害の報せ"}]}),
            ),
        )
        .unwrap();
    assert!(!context(&db, &s).contains(hidden));
}
#[test]
fn change_cancel_and_cross_multiple_deadlines_once_in_order() {
    let dir = tempfile::tempdir().unwrap();
    let db = open(&dir);
    let s = start(
        &db,
        json!({"events":[{"at":DUE,"what":RAID},{"at":LATER,"what":"朝市が開く"},{"at":DUE,"what":"鐘が響く"}]}),
    );
    let s = db
        .commit_scene(
            next(&db, &s),
            scene(
                BEFORE,
                "静かな夜。",
                json!({"events":[{"id":1,"at":LATER,"what":"砦の包囲"}],"cancel":[2]}),
            ),
        )
        .unwrap();
    let ctx = context(&db, &s);
    assert!(!ctx.contains(RAID) && !ctx.contains("朝市が開く"));
    assert!(ctx.find("鐘が響く").unwrap() < ctx.find("砦の包囲").unwrap());
    let a = json!({"id":3,"hidden":"鐘が鳴った"});
    let b = json!({"id":1,"hidden":"兵が集まった"});
    for outcomes in [json!([b, a]), json!([a]), json!([a, a])] {
        assert!(
            db.commit_scene(
                next(&db, &s),
                scene(LATER, "目覚めた", json!({"happened":outcomes}))
            )
            .is_err()
        );
    }
    let s = db
        .commit_scene(
            next(&db, &s),
            scene(LATER, "目覚めた", json!({"happened":[a,b]})),
        )
        .unwrap();
    let ctx = context(&db, &s);
    assert!(
        !ctx.contains("砦の包囲") && ctx.contains("兵が集まった") && ctx.contains("鐘が鳴った")
    );
    assert!(
        db.commit_scene(
            next(&db, &s),
            scene(
                LATER,
                "昼",
                json!({"events":[{"id":1,"at":"0318-04-04 09:00","what":"再発"}]})
            )
        )
        .is_err()
    );
}
#[test]
fn separate_activity_uses_personal_knowledge_and_only_unspent_time() {
    let dir = tempfile::tempdir().unwrap();
    let db = open(&dir);
    let s = start(
        &db,
        json!({
        "knowledge":[{"person":"リゼ","topic":"港","kind":"伝聞","belief":"東に桟橋がある","source":"港の地図","evidence":"地図を受け取って"}],
        "away":[{"person":"リゼ","goal":"港の調査","place":"街道","progress":"赤い荷札を持つ"},
        {"person":"ユキ","goal":"本人は対象外","place":"宿"},{"person":"架空の人","goal":"不明な人物","place":"宿"}],
        "events":[{"what":"渡し船の到着","who":["リゼ"],"at":DUE}]}),
    );
    let ctx = context(&db, &s);
    for word in ["港の調査", "東に桟橋がある", "赤い荷札を持つ", BEFORE] {
        assert!(ctx.contains(word))
    }
    for word in ["本人は対象外", "不明な人物"] {
        assert!(!ctx.contains(word))
    }
    let update = json!({"person":"リゼ","goal":"荷主を捜す","place":"港","progress":"船員から荷主を聞き出した"});
    let s = db
        .commit_scene(
            next(&db, &s),
            scene(BEFORE, "待つ", json!({"away":[update]})),
        )
        .unwrap();
    assert!(!context(&db, &s).contains("船員から"));
    let s = db.checkpoint(s.revision, "調査中".into()).unwrap();
    let slot = db.checkpoints(s.world_id.clone().unwrap()).unwrap()[0]
        .id
        .clone();
    let outcome = json!({"id":1,"hidden":"渡し船が北岸に着いた"});
    assert!(
        db.commit_scene(
            next(&db, &s),
            scene(DUE, "王宮にいる", json!({"happened":[outcome]}))
        )
        .is_err()
    );
    let s = db
        .commit_scene(
            next(&db, &s),
            scene(
                DUE,
                "王宮にいる",
                json!({"happened":[outcome],"away":[update]}),
            ),
        )
        .unwrap();
    let ctx = context(&db, &s);
    assert!(
        ctx.contains("船員から") && ctx.contains("渡し船が北岸") && !ctx.contains("渡し船の到着")
    );
    assert!(!format!("{:?}", db.suggest(s.revision.clone()).unwrap()).contains("船員から"));
    let redo = db.rewrite(s.revision.clone()).unwrap();
    assert!(!redo.request().input[0].content.contains("船員から"));
    let s = db
        .commit_scene(
            next(&db, &s),
            scene(LATER, "リゼが戻る。", json!({"returned":["リゼ"]})),
        )
        .unwrap();
    assert!(!context(&db, &s).contains("荷主を捜す"));
    let s = db.restore(s.revision, slot).unwrap();
    let ctx = context(&db, &s);
    assert!(ctx.contains("赤い荷札") && !ctx.contains("船員から") && !ctx.contains("渡し船が北岸"));
}

#[test]
fn simultaneous_arrivals_and_known_plans_are_handled_together() {
    let dir = tempfile::tempdir().unwrap();
    let db = open(&dir);
    let s = start(
        &db,
        json!({"events":[
        {"at":DUE,"what":"リゼが地図を受け取って出発した。","known":true},
        {"at":DUE,"what":"赤い花火が上がる"}]}),
    );
    let turn = next(&db, &s);
    let mut record =
        json!({"happened":[{"id":2,"evidence":"花火"},{"id":1,"evidence":"出発","stop":false}]});
    assert_eq!(
        db.commit_scene(turn.clone(), scene(LATER, "花火を見て出発", record.clone()))
            .unwrap_err(),
        StoryError::TimelineMismatch
    );
    record["happened"][0]["stop"] = json!(false);
    let s = db
        .commit_scene(turn, scene(LATER, "花火を見て出発", record))
        .unwrap();
    assert!(!context(&db, &s).contains("赤い花火"));
    for fields in [
        json!({"events":[{"at":"0318-04-31 23:59","what":"月末"}]}),
        json!({"events":[{"at":LATER,"what":"今"}]}),
        json!({"eventz":[]}),
    ] {
        assert!(
            db.commit_scene(next(&db, &s), scene(LATER, "朝", fields))
                .is_err()
        );
    }
}
