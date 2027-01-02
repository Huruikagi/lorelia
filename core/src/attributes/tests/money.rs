use super::*;

fn open(page: &str, name: &str, currency: &str, amount: i64, public: bool) -> Value {
    json!({"op":"create","page":page,"name":name,"public":public,
        "value":{"kind":"money","currency":currency,"amount":amount}})
}

fn purchase(buyer: &str, merchant: &str) -> Value {
    json!({"op":"gain","name":"パン","owner":"@player","qty":3,"price":10,
        "wallet":buyer,"merchant":merchant,"note":"食堂で買った","public":true,"evidence":"宿の鍵"})
}

fn scene(ops: Value, goods: Value) -> String {
    format!(
        "宿の鍵を受け取った。\n【記録】\n{}",
        json!({
        "at":"0042-04-01 07:00","summary":"食堂に到着","entries":[],"rules":[],
        "attributes":ops,"inventory":goods})
    )
}

fn history(db: &StoryStore, state: &StorySnapshot, id: &str) -> Vec<WalletEntry> {
    db.wallet_history(state.revision.clone(), id.to_owned(), state.turn_count)
        .unwrap()
}

#[test]
fn payments_and_purchases_use_the_same_balance_even_under_other_names() {
    let (dir, db, state) = start();
    let w = state.world.as_ref().unwrap();
    let shop = &w.pages[1].id;
    let init = db.prepare(state.revision.clone(), "食堂へ".into()).unwrap();
    let current = db
        .commit_scene(
            init,
            response(json!([
                open(&w.player, "旅費", "G", 100, true),
                open(&w.player, "小銭", "円", 200, true),
                open(shop, "店の資金", "G", 10, true),
                open(&w.pages[2].id, "隠し金庫", "G", 70, false)
            ])),
        )
        .unwrap();
    let wallets = rows(&db, &current);
    let a = &wallets[4].id;
    let b = &wallets[5].id;
    let store = &wallets[6].id;
    let secret = &wallets[7].id;
    let turn = db
        .prepare(current.revision.clone(), "泊まる".into())
        .unwrap();
    let paid = scene(
        json!([
            {"op":"pay","from":a,"to":store,"amount":30,"note":"宿代","evidence":"受け取った"},
            {"op":"pay","to":a,"amount":50,"note":"依頼報酬","evidence":"宿の鍵"},
            {"op":"pay","from":a,"amount":5,"note":"心付け","evidence":"宿の鍵"},
            {"op":"pay","from":secret,"amount":10,"note":"秘密の支払先"},
        ]),
        json!([purchase(a, store)]),
    );
    let done = db.commit_scene(turn.clone(), paid.clone()).unwrap();
    assert_eq!(db.commit_scene(turn, paid), Err(StoryError::Conflict));
    drop(db);
    let db = StoryStore::open(dir.path().join("test.db").to_str().unwrap().into()).unwrap();
    let ledger = history(&db, &done, a);
    assert_eq!(
        ledger
            .iter()
            .map(|e| (e.delta, e.balance))
            .collect::<Vec<_>>(),
        [(-30, 85), (-5, 115), (50, 120), (-30, 70), (0, 100)]
    );
    assert!(ledger[4].opening);
    assert_eq!(ledger[0].at, "0042-04-01 07:00");
    assert_eq!(ledger[0].note, "パン × 3");
    assert_eq!(history(&db, &done, store)[0].balance, 70);
    assert_eq!(history(&db, &done, b)[0].balance, 200);
    assert!(history(&db, &done, secret).is_empty());
    assert_eq!(
        db.wallet_history(done.revision.clone(), a.clone(), 1)
            .unwrap()
            .len(),
        1
    );
    let prompt = &db.suggest(done.revision.clone()).unwrap().input[0].content;
    assert!(!prompt.contains(secret) && !prompt.contains("隠し金庫"));
    let live = rows(&db, &done);
    assert!(matches!(
        live[7].value,
        AttributeValue::Money { amount: 60, .. }
    ));
    assert_eq!(live[0], wallets[0]); // ordinary number named 所持金
}

#[test]
fn rejected_transactions_leave_no_partial_entries_or_items() {
    let (_dir, db, state) = start();
    let w = state.world.as_ref().unwrap();
    let prepared = db.prepare(state.revision.clone(), "宿へ".into()).unwrap();
    let current = db
        .commit_scene(
            prepared,
            response(json!([
                open(&w.player, "旅費", "G", 100, true),
                open(&w.player, "小銭", "円", 2, true),
                open(&w.pages[1].id, "店の資金", "G", i64::MAX, true)
            ])),
        )
        .unwrap();
    let wallets = rows(&db, &current);
    let a = &wallets[4].id;
    let other = &wallets[5].id;
    let store = &wallets[6].id;
    let turn = db.prepare(current.revision.clone(), "買う".into()).unwrap();
    let purchase_item = purchase(a, store);
    let mut plain = purchase_item.clone();
    plain.as_object_mut().unwrap().remove("merchant");
    let mut ambiguous = plain.clone();
    ambiguous.as_object_mut().unwrap().remove("wallet");
    let pay = json!({"op":"pay","from":a,"amount":30,"note":"代金","evidence":"宿の鍵"});
    for (ops, goods) in [
        (json!([pay]), json!([plain])),
        (json!([]), json!([ambiguous])),
        (json!([]), json!([purchase_item])),
        (json!([pay, pay]), json!([])),
        (json!([open(&w.player, "別の名", "G", 3, true)]), json!([])),
        (
            json!([{"op":"pay","from":a,"to":other,"amount":5,"note":"両替","evidence":"宿の鍵"}]),
            json!([]),
        ),
        (
            json!([{"op":"pay","from":a,"to":a,"amount":5,"note":"自分","evidence":"宿の鍵"}]),
            json!([]),
        ),
        (
            json!([{"op":"pay","from":a,"amount":-1,"note":"返金","evidence":"宿の鍵"}]),
            json!([]),
        ),
        (
            json!([{"op":"pay","from":a,"amount":101,"note":"不足","evidence":"宿の鍵"}]),
            json!([]),
        ),
        (
            json!([{"op":"pay","from":a,"amount":5,"note":"事実なし","evidence":"宿を出た"}]),
            json!([]),
        ),
        (json!([{"op":"add","id":a,"delta":-10}]), json!([])),
    ] {
        assert!(db.commit_scene(turn.clone(), scene(ops, goods)).is_err());
    }
    assert_eq!(db.snapshot().unwrap(), current);
    assert_eq!(rows(&db, &current), wallets);
    assert!(
        db.inventory(current.revision.clone(), None)
            .unwrap()
            .items
            .is_empty()
    );
    assert_eq!(history(&db, &current, a).len(), 1);
}

#[test]
fn ledger_tracks_rewrites_saves_and_forks_even_when_net_change_is_zero() {
    let (_dir, db, state) = start();
    let page = &state.world.as_ref().unwrap().player;
    let first = db.prepare(state.revision.clone(), "旅立つ".into()).unwrap();
    let start=db.commit_scene(first,response(json!([
        open(page,"旅費","G",90,true),
        {"op":"pay","to":{"page":page,"currency":"G"},"amount":10,"note":"お祝い","evidence":"宿の鍵"}
    ]))).unwrap();
    let id = rows(&db, &start)[4].id.clone();
    let book = start.world_id.clone().unwrap();
    let saved = db.checkpoint(start.revision, "宿泊前".into()).unwrap();
    let slot = db.checkpoints(book.clone()).unwrap()[0].id.clone();
    let pending = db.prepare(saved.revision.clone(), "泊まる".into()).unwrap();
    let done = db
        .commit_scene(
            pending,
            response(json!([
                {"op":"pay","from":id,"amount":30,"note":"一泊","evidence":"宿の鍵"},
                {"op":"pay","to":id,"amount":30,"note":"返金","evidence":"受け取った"}
            ])),
        )
        .unwrap();
    assert_eq!(history(&db, &done, &id).len(), 4);
    let fork = db.branch_book(done.revision, 2, "別の宿".into()).unwrap();
    assert_eq!(history(&db, &fork, &id)[0].balance, 100);
    let again = db.rewrite(fork.revision).unwrap();
    let changed = db
        .commit_scene(
            again,
            response(json!([
                {"op":"pay","from":id,"amount":10,"note":"素泊まり","evidence":"宿の鍵"}
            ])),
        )
        .unwrap();
    assert_eq!(history(&db, &changed, &id).len(), 3);
    assert_eq!(history(&db, &changed, &id)[0].balance, 90);
    let orig = db.select_book(changed.revision, book, false).unwrap();
    assert_eq!(history(&db, &orig, &id).len(), 4);
    let loaded = db.restore(orig.revision, slot).unwrap();
    assert_eq!(history(&db, &loaded, &id).len(), 2);
    assert_eq!(history(&db, &loaded, &id)[0].balance, 100);
}
