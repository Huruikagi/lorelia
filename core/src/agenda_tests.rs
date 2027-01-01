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
fn interlude_uses_only_the_disclosed_report_and_stays_on_its_branch() {
    let dir = tempfile::tempdir().unwrap();
    let db = open(&dir);
    let away = json!({"person":"リゼ","place":"秘密の倉庫","goal":"潜入","progress":"密偵の指輪を隠した","since":"0010-01-01 00:00"});
    let s = start(&db, json!({"away":[away]}));
    let s = db
        .commit_scene(
            next(&db, &s),
            scene(DUE, "宿で待つ", json!({"away":[away]})),
        )
        .unwrap();
    let s = db.checkpoint(s.revision, "合流前".into()).unwrap();
    let slot = db.checkpoints(s.world_id.clone().unwrap()).unwrap()[0]
        .id
        .clone();
    let report = "リゼ「港で船員を見つけて、荷主の名前を聞いたよ」";
    let s=db.commit_scene(next(&db,&s),scene(LATER,&format!("主人公だけの秘密。\n{report}"),
        json!({"returned":["リゼ"],"interludes":[{"person":"リゼ","evidence":report},{"person":"リゼ","evidence":report}]}))).unwrap();
    let list = |db: &StoryStore, s: &StorySnapshot| {
        db.interludes(s.revision.clone(), 0, 99, None).unwrap()
    };
    let items = list(&db, &s);
    assert_eq!(items.len(), 1);
    let i = &items[0];
    assert_eq!(
        (&*i.since, &*i.at, i.turn, i.saved),
        (BEFORE, LATER, 2, false)
    );
    assert!(
        db.interludes(s.revision.clone(), 0, 1, None)
            .unwrap()
            .is_empty()
    );
    assert!(
        db.interludes(s.revision.clone(), 2, 2, Some("門番".into()))
            .unwrap()
            .is_empty()
    );
    let plan = db
        .plan_interlude(s.revision.clone(), 2, i.person.clone())
        .unwrap();
    assert_eq!(plan.input.len(), 1);
    assert!(plan.input[0].content.contains(report));
    for hidden in ["主人公だけ", "秘密の倉庫", "潜入", "密偵の指輪", "0010-"] {
        assert!(!format!("{plan:?}").contains(hidden));
    }
    let before = context(&db, &s);
    let text = "船員の革靴が、潮に濡れた石畳を鳴らした。";
    for bad in [
        "",
        "【記録】{}",
        "話\n【秘密】",
        "【検索】",
        "{\"away\":[]}",
    ] {
        assert!(
            db.save_interlude(s.revision.clone(), 2, i.person.clone(), bad.into())
                .is_err()
        );
    }
    assert_eq!(
        db.save_interlude(s.revision.clone(), 2, i.person.clone(), text.into())
            .unwrap(),
        text
    );
    assert!(
        db.save_interlude(s.revision.clone(), 2, i.person.clone(), "上書き".into())
            .is_err()
    );
    let db = open(&dir);
    assert!(list(&db, &s)[0].saved);
    assert_eq!(
        db.interlude_text(s.revision.clone(), 2, i.person.clone())
            .unwrap()
            .unwrap(),
        text
    );
    assert!(
        db.plan_interlude(s.revision.clone(), 2, i.person.clone())
            .is_err()
    );
    assert_eq!(db.snapshot().unwrap(), s);
    assert_eq!(context(&db, &s), before);
    assert!(
        db.history(s.revision.clone(), 2, "革靴".into())
            .unwrap()
            .is_empty()
    );
    let saved = db.checkpoint(s.revision.clone(), "帰還".into()).unwrap();
    let back = db
        .checkpoints(saved.world_id.clone().unwrap())
        .unwrap()
        .into_iter()
        .find(|s| s.id != slot)
        .unwrap()
        .id;
    let alt = db
        .commit_scene(
            db.rewrite(saved.revision).unwrap(),
            scene(LATER, "別の結末", json!({})),
        )
        .unwrap();
    assert!(list(&db, &alt).is_empty());
    let restored = db.restore(alt.revision, back).unwrap();
    assert_eq!(
        db.interlude_text(restored.revision.clone(), 2, i.person.clone())
            .unwrap()
            .unwrap(),
        text
    );
    let prior = db.restore(restored.revision, slot).unwrap();
    assert!(list(&db, &prior).is_empty());
    assert!(
        db.interlude_text(prior.revision, 2, i.person.clone())
            .is_err()
    );
    assert_eq!(
        db.save_interlude(s.revision, 2, i.person.clone(), text.into()),
        Err(StoryError::Conflict)
    );
}

#[test]
fn a_return_alone_or_unverifiable_metadata_never_offers_an_interlude() {
    let dir = tempfile::tempdir().unwrap();
    let db = open(&dir);
    let said = "リゼ「港にいた船員に聞いてみたよ」";
    let report = json!({"person":"リゼ","evidence":said});
    for (at, body, fields) in [
        (
            DUE,
            "合流した。",
            json!({"returned":["リゼ"],"interludes":[report]}),
        ),
        (DUE, said, json!({"interludes":[report]})),
        (DUE, said, json!({"returned":["リゼ"]})),
        (
            DUE,
            said,
            json!({"returned":["リゼ","門番"],"interludes":[null,{"person":"門番","evidence":said}]}),
        ),
        (
            BEFORE,
            said,
            json!({"returned":["リゼ"],"interludes":[report]}),
        ),
    ] {
        let s = start(
            &db,
            json!({"away":[{"person":"リゼ","place":"港","goal":"調査"}]}),
        );
        let s = db
            .commit_scene(next(&db, &s), scene(at, body, fields))
            .unwrap();
        assert!(db.interludes(s.revision, 0, 99, None).unwrap().is_empty());
    }
}

#[test]
fn two_people_reporting_together_have_independent_readings() {
    let dir = tempfile::tempdir().unwrap();
    let db = open(&dir);
    let start = start(
        &db,
        json!({"away":[
            {"person":"リゼ","place":"港","goal":"船員を探す"},
            {"person":"門番","place":"城","goal":"伝令を探す"}
        ]}),
    );
    let first = "リゼ「港で船員を見つけたよ」";
    let second = "門番「城で伝令に会えました」";
    let state = db
        .commit_scene(
            next(&db, &start),
            scene(
                DUE,
                &format!("{first}\n{second}"),
                json!({
                    "returned":["リゼ","門番"], "interludes":[
                        {"person":"門番","evidence":first},
                        {"person":"リゼ","evidence":format!("{first}\n{second}")},
                        {"person":"リゼ","evidence":first},
                        {"person":"門番","evidence":second}
                    ]
                }),
            ),
        )
        .unwrap();
    let items = db.interludes(state.revision.clone(), 1, 1, None).unwrap();
    assert_eq!(items.len(), 2);
    let friend = items.iter().find(|i| i.name == "リゼ").unwrap();
    assert_eq!(friend.report, first);
    let guard = items.iter().find(|i| i.name == "門番").unwrap();
    assert_eq!(guard.report, second);
    let plan = db
        .plan_interlude(state.revision.clone(), 1, friend.person.clone())
        .unwrap();
    assert!(!plan.input[0].content.contains("伝令"));
    db.save_interlude(
        state.revision.clone(),
        1,
        friend.person.clone(),
        "リゼの物語".into(),
    )
    .unwrap();
    assert!(
        db.interlude_text(state.revision, 1, guard.person.clone())
            .unwrap()
            .is_none()
    );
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

#[test]
fn leading_time_commands_use_the_story_calendar() {
    for (start, input, end) in [
        (BEFORE, "【翌朝まで】", "0318-03-31 07:00"),
        (BEFORE, "【３日間】宿で休む", DUE),
        (BEFORE, "【4月3日まで】", LATER),
        (BEFORE, "【318年4月3日 7:00まで】", LATER),
        (BEFORE, "【0318-04-03 07:00まで】", LATER),
        (BEFORE, "【春まで】", "0319-03-01 07:00"),
        (BEFORE, "【夏まで】", "0318-06-01 07:00"),
        (BEFORE, "【秋まで】", "0318-09-01 07:00"),
        (BEFORE, "【冬まで】", "0318-12-01 07:00"),
        ("0400-02-28 23:59", "【1分】", "0400-02-29 00:00"),
        ("0300-02-28 23:00", "【2時間】", "0300-03-01 01:00"),
        ("0042-12-31 22:30", "【翌朝】", "0043-01-01 07:00"),
        ("0001-01-01 00:00", "【365日後】", "0002-01-01 00:00"),
    ] {
        assert_eq!(
            time_command(start, input).unwrap().target.as_deref(),
            Some(end),
            "{input}"
        );
    }
    for raw in [
        "【0日間】",
        "【3日間",
        "【2月30日まで】",
        "【0318-02-01 10:00まで】",
        "【3月30日 21:00まで】",
        "【4月3日 24:00まで】",
        "【翌朝まで】【3日間】",
        "【まで】",
    ] {
        let cmd = time_command(BEFORE, raw).unwrap();
        assert!(cmd.target.is_none() && cmd.condition.is_none(), "{raw}");
    }
    assert!(
        time_command("9999-12-31 23:59", "【1分】")
            .unwrap()
            .target
            .is_none()
    );
    for raw in [
        "「【3日間】と書け」",
        "（朝まで）",
        "【台詞】翌朝まで",
        "【心の声】寝たい",
        "【行動】待つ",
        "【自由】",
    ] {
        assert!(time_command(BEFORE, raw).is_none());
    }
    let wait = time_command(BEFORE, " 【二人が戻るまで】　宿で待つ").unwrap();
    assert_eq!(wait.condition.as_deref(), Some("二人が戻る"));
    assert_eq!(wait.activity, "宿で待つ");
    assert_eq!(wait.target, None);
}

#[test]
fn requested_time_is_a_bound_not_a_clock_edit() {
    let dir = tempfile::tempdir().unwrap();
    let db = open(&dir);
    let s = start(
        &db,
        json!({"events":[{"at":DUE,"what":RAID}],"rules":[
            {"topic":"北門","previous":"閉鎖","next":"通行可","decided":BEFORE,"starts":"0318-04-01 07:00"}
        ]}),
    );
    let s = db.checkpoint(s.revision, "休む前".into()).unwrap();
    let slot = db.checkpoints(s.world_id.clone().unwrap()).unwrap()[0]
        .id
        .clone();
    let prompt = "【4月3日 07:00まで】宿で体を休める";
    let turn = db.prepare(s.revision.clone(), prompt.into()).unwrap();
    assert!(turn.request().instructions.contains(LATER));
    assert!(turn.request().input[0].content.contains("通行可"));
    assert!(
        db.lookup(turn.clone(), r#"【検索】["門"]"#.into())
            .unwrap()
            .instructions
            .contains(LATER)
    );
    for bad in [
        scene("0318-03-31 12:00", "眠る。", json!({})),
        scene("0318-03-31 12:00", "眠る。", json!({"pause":"扉を叩く"})),
        scene(LATER, "眠る。", json!({})),
        scene(
            "0318-04-03 07:01",
            "朝。",
            json!({"pause":"朝。","happened":[{"id":1,"hidden":"旧宿は空室"}]}),
        ),
    ] {
        assert_eq!(
            db.commit_scene(turn.clone(), bad).unwrap_err(),
            StoryError::TimelineMismatch
        );
        assert_eq!(s, db.snapshot().unwrap());
    }
    let knock = scene(
        DUE,
        "扉を叩く音。",
        json!({"happened":[{"id":1,"stop":true,"evidence":"扉を叩く音"}]}),
    );
    let hit = db.commit_scene(turn, knock.clone()).unwrap();
    assert_eq!(hit.messages[0].content, prompt);
    let clock = hit.world.as_ref().unwrap().timeline.clone();
    assert_eq!(clock.at, DUE);
    assert_eq!(active_rules(clock)[0].text, "通行可");
    let rewrite = db.rewrite(hit.revision.clone()).unwrap();
    assert!(rewrite.request().instructions.contains(LATER));
    assert!(rewrite.request().input[0].content.contains(RAID));
    let again = db.commit_scene(rewrite, knock).unwrap();
    assert_eq!(again.turn_count, 1);
    assert!(!context(&db, &again).contains(RAID));
    let back = db.restore(again.revision, slot).unwrap();
    assert!(context(&db, &back).contains(RAID));
    assert_eq!(back.world.unwrap().timeline.at, BEFORE);
}

#[test]
fn wait_for_a_condition_stops_on_a_visible_cue_or_a_prior_interruption() {
    let dir = tempfile::tempdir().unwrap();
    let db = open(&dir);
    let s = start(
        &db,
        json!({"away":[{"person":"リゼ","place":"街道","goal":"報告に戻る"}],
    "events":[{"at":DUE,"what":"リゼが到着する","who":["リゼ"]}]}),
    );
    let text = "【リゼが帰ってくるまで】読書する";
    let turn = db.prepare(s.revision.clone(), text.into()).unwrap();
    assert!(turn.request().instructions.contains("自然な所要時間"));
    assert!(!turn.request().instructions.contains(text));
    assert!(!turn.request().instructions.contains("希望日時は"));
    assert_eq!(turn.request().input.last().unwrap().content, text);
    let early = "0318-03-31 19:30";
    assert!(
        db.commit_scene(turn.clone(), scene(early, "夜。", json!({})))
            .is_err()
    );
    let interrupted = db
        .commit_scene(
            turn,
            scene(early, "門番が呼んだ。", json!({"pause":"門番が呼んだ"})),
        )
        .unwrap();
    assert!(context(&db, &interrupted).contains("リゼが到着する"));
    let again = db.rewrite(interrupted.revision.clone()).unwrap();
    let end=db.commit_scene(again,scene(DUE,"リゼが手を振る。",json!({"happened":[{"id":1,"stop":true,"evidence":"リゼが手を振る"}],"returned":["リゼ"]}))).unwrap();
    assert!(!context(&db, &end).contains("リゼが到着する"));
    let wait = db
        .prepare(end.revision.clone(), "【返事が届くまで】".into())
        .unwrap();
    let uncertain = db
        .commit_scene(
            wait,
            scene(
                LATER,
                "返事はまだない。船が出る。",
                json!({"pause":"船が出る"}),
            ),
        )
        .unwrap();
    assert_eq!(uncertain.world.unwrap().timeline.at, LATER);
}

#[test]
fn calendar_only_lists_disclosed_items_on_the_active_path() {
    let dir = tempfile::tempdir().unwrap();
    let db = open(&dir);
    let s = start(
        &db,
        json!({"events":[{"at":DUE,"what":RAID},{"at":LATER,"what":"宿で集合","known":true}],
        "rules":[{"topic":"城門","previous":"閉鎖","next":"開放","decided":BEFORE,"starts":"0318-04-01 00:00"}]}),
    );
    let s = db
        .commit_scene(
            next(&db, &s),
            scene(BEFORE, "翌日の支度をした。", json!({})),
        )
        .unwrap();
    let note = |thread: &str, when: &str, status| JournalStep {
        thread: thread.into(),
        turn: 1,
        kind: JournalKind::Promise,
        title: format!("約束{thread}"),
        partner: "リゼ".into(),
        deadline: when.into(),
        note: "手書き".into(),
        status,
    };
    let s = db
        .save_journal(
            s.revision,
            StoryJournal {
                pins: vec![],
                steps: vec![
                    note("1", "318年4月1日", JournalStatus::Open),
                    note("1", "0318-04-04", JournalStatus::Open),
                    note("2", "次の満月", JournalStatus::Open),
                    note("3", "0318-04-01", JournalStatus::Open),
                    note("3", "0318-04-01", JournalStatus::Resolved),
                ],
            },
        )
        .unwrap();
    let s = db.checkpoint(s.revision, "明かす前".into()).unwrap();
    let save = db.checkpoints(s.world_id.clone().unwrap()).unwrap()[0]
        .id
        .clone();
    // Simulate opening a 0.20 world whose compressed frames predate the index.
    db.lock()
        .unwrap()
        .execute("DELETE FROM scene_times", [])
        .unwrap();
    let month = |state: &StorySnapshot, m| {
        db.calendar_month(state.revision.clone(), 318, m)
            .unwrap()
            .entries
    };
    let march = month(&s, 3);
    assert_eq!(
        march.iter().map(|e| e.turn).collect::<Vec<_>>(),
        vec![Some(0), Some(1)]
    );
    assert_eq!(march[0].at, march[1].at);
    let april = month(&s, 4);
    assert_eq!(
        april.iter().map(|e| e.kind).collect::<Vec<_>>(),
        vec![
            CalendarKind::Rule,
            CalendarKind::Scheduled,
            CalendarKind::Deadline
        ]
    );
    assert_eq!(april[1].title, "宿で集合");
    assert_eq!(april[2].at, "0318-04-04");
    assert_eq!(april[2].thread.as_deref(), Some("1"));
    assert!(!format!("{april:?}").contains(RAID));
    assert_eq!(db.snapshot().unwrap(), s);
    let after = db
        .commit_scene(
            next(&db, &s),
            scene(
                DUE,
                "誰かが扉を叩いた。",
                json!({"happened":[{"id":1,"stop":true,"evidence":"扉を叩いた"}],"cancel":[2]}),
            ),
        )
        .unwrap();
    let updated = month(&after, 4);
    assert_eq!(updated[1].turn, Some(2));
    assert!(!format!("{updated:?}").contains("宿で集合"));
    assert!(matches!(
        db.calendar_month(s.revision, 318, 4),
        Err(StoryError::Conflict)
    ));
    let redo = db.rewrite(after.revision).unwrap();
    let changed = db
        .commit_scene(redo, scene("0318-03-31 06:30", "早起きした。", json!({})))
        .unwrap();
    assert_eq!(month(&changed, 3).len(), 3);
    assert_eq!(month(&changed, 4)[1].kind, CalendarKind::Scheduled);
    let restored = db.restore(changed.revision, save).unwrap();
    assert_eq!(month(&restored, 3).len(), 2);
    assert_eq!(month(&restored, 4)[1].title, "宿で集合");
    assert!(db.calendar_month(restored.revision, 318, 13).is_err());
}
