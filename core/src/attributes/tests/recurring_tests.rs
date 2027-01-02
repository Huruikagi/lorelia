use super::*;

fn scene(at: &str, ops: Value, edits: Value) -> String {
    format!(
        "宿の主人が扉を叩いた。\n【記録】\n{}",
        json!({
            "at":at,"entries":[],"rules":[],"summary":"宿に滞在中","attributes":ops,"recurring":edits
        })
    )
}
fn pause(at: &str) -> String {
    scene(at, json!([]), json!([])).replace("\"summary\":", "\"pause\":\"扉を叩いた\",\"summary\":")
}
fn advance(db: &StoryStore, s: &StorySnapshot, at: &str, edits: Value) -> StorySnapshot {
    let p = db.prepare(s.revision.clone(), "滞在".into()).unwrap();
    db.commit_scene(p, scene(at, json!([]), edits)).unwrap()
}
fn schedule(db: &StoryStore, s: &StorySnapshot) -> crate::ScheduleSnapshot {
    db.schedules(s.revision.clone(), s.turn_count).unwrap()
}
fn room(db: &StoryStore, s: &StorySnapshot) -> StorySnapshot {
    let p = db.prepare(s.revision.clone(), "長期滞在".into()).unwrap();
    let page = &s.world.as_ref().unwrap().player;
    db.commit_scene(p,scene("0042-03-31 19:00",
        json!([{"op":"create","page":page,"name":"旅費","public":true,"value":{"kind":"money","amount":100,"currency":"G"}}]),
        json!([{"op":"schedule","page":page,"name":"宿代","public":true,"every":1,"unit":"day","next":"0042-04-01 07:00","action":{"kind":"add","item":"旅費","delta":-30}}]))).unwrap()
}

#[test]
fn unpaid_fourth_morning_rewrite_restore_checkout_and_fork() {
    let (_dir, db, state) = start();
    let agreed = room(&db, &state);
    let book = agreed.world_id.clone().unwrap();
    let page = agreed.world.as_ref().unwrap().player.clone();
    let wallet = rows(&db, &agreed)[4].id.clone();
    let saved = db.checkpoint(agreed.revision, "契約".into()).unwrap();
    let checkpoint = db.checkpoints(book.clone()).unwrap()[0].id.clone();
    let turn = db
        .prepare(
            saved.revision.clone(),
            "【42年4月7日 7:00まで】研究する".into(),
        )
        .unwrap();
    assert_eq!(
        db.commit_scene(
            turn.clone(),
            scene("0042-04-07 07:00", json!([]), json!([]))
        ),
        Err(StoryError::TimelineMismatch)
    );
    assert!(turn.request().input[0].content.contains("0042-04-04 07:00"));
    let hint = turn.schedule_correction().unwrap();
    assert!(hint.contains("0042-04-04 07:00") && hint.contains("-90G"));
    assert_eq!(db.snapshot().unwrap(), saved);
    let stopped = db.commit_scene(turn, pause("0042-04-04 07:00")).unwrap();
    let history = db
        .wallet_history(stopped.revision.clone(), wallet.clone(), 2)
        .unwrap();
    assert_eq!(
        (history.len(), history[0].delta, history[0].balance),
        (2, -90, 10)
    );
    assert!(schedule(&db, &stopped).results[0].contains("未払い"));
    let p = db.rewrite(stopped.revision.clone()).unwrap();
    let rewritten = db.commit_scene(p, pause("0042-04-04 07:00")).unwrap();
    let talk = advance(&db, &rewritten, "0042-04-04 07:00", json!([]));
    assert!(schedule(&db, &talk).results.is_empty());
    assert_eq!(schedule(&db, &talk).upcoming[0].next, "0042-04-05 07:00");
    assert_eq!(
        db.wallet_history(talk.revision.clone(), wallet, 3).unwrap(),
        history
    );
    let fork = db.branch_book(talk.revision, 2, "断る".into()).unwrap();
    assert!(schedule(&db, &fork).results[0].contains("未払い"));
    let source = db.select_book(fork.revision, book, false).unwrap();
    let restored = db.restore(source.revision, checkpoint).unwrap();
    let left = advance(
        &db,
        &restored,
        "0042-04-02 08:00",
        json!([{"op":"cancel","page":page,"name":"宿代"}]),
    );
    assert!(schedule(&db, &left).upcoming.is_empty());
    let later = advance(&db, &left, "0042-05-01 07:00", json!([]));
    assert!(matches!(
        rows(&db, &later)[4].value,
        AttributeValue::Money { amount: 40, .. }
    ));
}

#[test]
fn guard_cap_calendar_hidden_month_end_and_state() {
    let (_dir, db, state) = start();
    let page = &state.world.as_ref().unwrap().pages[1].id;
    let s = advance(
        &db,
        &state,
        "0042-03-31 20:00",
        json!([
            {"op":"schedule","page":page,"name":"極秘巡回","public":false,"next":"0042-03-31 21:00","every":1,"unit":"hour","action":{"kind":"add","item":"警戒度","delta":4}},
            {"op":"schedule","page":"@world","name":"出動の鐘","public":true,"next":"0042-05-31 07:00","every":1,"unit":"month","action":{"kind":"set","item":"衛兵隊","label":"出動中"}},
            {"op":"schedule","page":"@world","name":"当直","public":true,"next":"0042-04-01 09:00","every":1,"unit":"week","when":{"item":"衛兵隊","is":"出動中"},"action":{"kind":"event","stop":false},"end":"0042-04-30 09:00"}
        ]),
    );
    let cal = db.calendar_month(s.revision.clone(), 42, 3).unwrap();
    assert_eq!(cal.schedules.len(), 2);
    assert!(
        !cal.entries
            .iter()
            .any(|e| e.kind == crate::CalendarKind::Scheduled)
    );
    assert!(!format!("{:?}", db.suggest(s.revision.clone()).unwrap()).contains("極秘巡回"));
    let june = advance(&db, &s, "0042-06-30 07:00", json!([]));
    let shown = schedule(&db, &june);
    assert_eq!(shown.results.len(), 1);
    assert!(shown.results[0].contains("2回"));
    assert_eq!(shown.upcoming[0].next, "0042-07-31 07:00");
    assert!(matches!(
        rows(&db, &june)[1].value,
        AttributeValue::Number { amount: 100, .. }
    ));
    assert!(matches!(&rows(&db,&june)[3].value,AttributeValue::State{label,..} if label=="出動中"));
}

#[test]
fn duplicate_charge_rejected_and_price_can_change() {
    let (_dir, db, state) = start();
    let s = room(&db, &state);
    let wallet = rows(&db, &s)[4].clone();
    let p = db.prepare(s.revision.clone(), "泊まる".into()).unwrap();
    let pay =
        json!([{"op":"pay","from":wallet.id,"amount":30,"note":"宿代","evidence":"扉を叩いた"}]);
    assert_eq!(
        db.commit_scene(p, scene("0042-04-01 07:00", pay, json!([]))),
        Err(StoryError::TimelineMismatch)
    );
    let s = advance(
        &db,
        &s,
        "0042-04-01 07:00",
        json!([{"op":"schedule","page":wallet.page,"name":"宿代","public":true,
        "every":1,"unit":"day","next":"0042-04-02 07:00","action":{"kind":"add","item":"旅費","delta":-20}}]),
    );
    let next = advance(&db, &s, "0042-04-02 07:00", json!([]));
    assert!(matches!(
        rows(&db, &next)[4].value,
        AttributeValue::Money { amount: 50, .. }
    ));
}

#[test]
fn local_table_outcome_is_frozen_for_the_corrected_narration() {
    let (_dir, db, s) = start();
    let p = db.prepare(s.revision, "天候".into()).unwrap();
    db.prepare_tables(p.clone()).unwrap();
    let req = p.chance_request(p.request(), crate::Chance::Standard);
    p.roll_dice(req,r#"【ダイス】{"reason":"天候","table":"空模様","usage":"朝","dice":"1d2","outcomes":[{"max":1,"result":"晴れ"},{"max":2,"result":"小雨"}]}"#.into()).unwrap();
    let s = db
        .commit_scene(p, scene("0042-03-31 19:00", json!([]), json!([])))
        .unwrap();
    let s = advance(
        &db,
        &s,
        "0042-03-31 20:00",
        json!([{"op":"schedule","page":"@world","name":"天候","public":true,
        "every":1,"unit":"day","next":"0042-04-01 07:00","action":{"kind":"draw","table":"空模様"}}]),
    );
    let p = db.prepare(s.revision.clone(), "待つ".into()).unwrap();
    let response = scene("0042-04-02 08:00", json!([]), json!([]));
    assert_eq!(
        db.commit_scene(p.clone(), response.clone()),
        Err(StoryError::TimelineMismatch)
    );
    let hint = p.schedule_correction().unwrap();
    let next = db.commit_scene(p, response).unwrap();
    assert!(hint.contains(&schedule(&db, &next).results[0]));
    let off = db.prepare(next.revision, "休む".into()).unwrap();
    off.chance_request(off.request(), crate::Chance::Off);
    let rested = db
        .commit_scene(off.clone(), scene("0042-04-05 08:00", json!([]), json!([])))
        .unwrap();
    assert!(off.schedule_correction().is_none());
    let snapshot = schedule(&db, &rested);
    assert!(snapshot.results.is_empty());
    assert_eq!(snapshot.upcoming[0].next, "0042-04-06 07:00");
}

#[test]
fn event_stops_at_first_visit_and_simultaneous_charges_do_not_replay() {
    let (_dir, db, state) = start();
    let visitor = advance(
        &db,
        &state,
        "0042-03-31 18:40",
        json!([
            {"op":"schedule","page":"@world","name":"行商人","public":true,"every":5,"unit":"day","next":"0042-04-01 07:00","action":{"kind":"event","stop":true}}
        ]),
    );
    let s = room(&db, &visitor);
    let turn = db.prepare(s.revision.clone(), "一週間休む".into()).unwrap();
    assert_eq!(
        db.commit_scene(
            turn.clone(),
            scene("0042-04-07 07:00", json!([]), json!([]))
        ),
        Err(StoryError::TimelineMismatch)
    );
    let stopped = db.commit_scene(turn, pause("0042-04-01 07:00")).unwrap();
    assert_eq!(schedule(&db, &stopped).results.len(), 2);
    assert_eq!(schedule(&db, &stopped).upcoming[1].next, "0042-04-06 07:00");
    let talk = advance(&db, &stopped, "0042-04-01 07:00", json!([]));
    assert!(schedule(&db, &talk).results.is_empty());
    assert!(matches!(
        rows(&db, &talk)[4].value,
        AttributeValue::Money { amount: 70, .. }
    ));
}
