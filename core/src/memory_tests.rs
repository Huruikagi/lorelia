use super::*;
use rusqlite::params;
use serde_json::json;
use std::sync::Arc;

fn fixture() -> Arc<StoryStore> {
    let db = StoryStore::open(":memory:".into()).unwrap();
    let world = parse_world(json!({
        "title":"王都","setting":"門を守る","player":"ユキ","situation":"春",
        "pages":[{"title":"ユキ","category":"人物","sections":[{"heading":"職業","body":"門番"}]}]
    }).to_string()).unwrap();
    let draft = db.new_book(db.snapshot().unwrap().revision, world).unwrap();
    let opening = db.prepare_opening(draft.revision).unwrap();
    db.commit(opening, "日が沈んだ。".into()).unwrap();
    db
}

fn response(reply: &str, recap: &str) -> String {
    format!(
        "{reply}\n【記録】\n{}",
        json!({"at":"0021-01-01 00:00","summary":"北門で待機","recap":recap,"entries":[],"rules":[]})
    )
}

#[test]
fn recent_boundary_history_and_optional_search() {
    let db = fixture();
    let mut state = db.snapshot().unwrap();
    for n in 1..=75 {
        let turn = db
            .prepare(state.revision, format!("声をかける{n}"))
            .unwrap();
        let text = match n {
            2 => "「雨なら鐘を三度鳴らす」".to_string(),
            _ => format!("本文第{n}話"),
        };
        state = db
            .commit_scene(turn, response(&text, &format!("要約第{n}話")))
            .unwrap();
        if n == 7 {
            let req = db
                .prepare(state.revision.clone(), "進む".into())
                .unwrap()
                .request();
            assert!(req.input[0].content.contains("要約第1話"));
            assert!(!req.input[0].content.contains("要約第2話"));
            assert_eq!(req.input[1].content, "声をかける2");
        }
    }
    let req = db
        .prepare(state.revision.clone(), "あの合図は？".into())
        .unwrap();
    let input = req.request().input;
    assert_eq!(input.len(), 14);
    assert!(input[0].content.contains("要約第69話"));
    assert!(!input[0].content.contains("鐘を三度"));
    assert_eq!(input[1].content, "声をかける70");
    let lookup = db
        .lookup(req.clone(), r#"【検索】["雨","鐘"]"#.into())
        .unwrap();
    for fragment in [
        "本文第1話",
        "雨なら鐘を三度鳴らす",
        "本文第3話",
        "声をかける2",
    ] {
        assert!(lookup.input[0].content.contains(fragment));
    }
    assert!(!lookup.instructions.contains("【検索】"));
    assert_eq!(lookup.input.last(), input.last());
    let missing = db
        .lookup(req.clone(), r#"【検索】["存在しない言葉"]"#.into())
        .unwrap();
    assert!(missing.input[0].content.contains("見つかりません"));
    assert!(missing.instructions.contains("断定しません"));
    for invalid in [
        "【検索】[]",
        "【検索】{}",
        "【検索】[\"a\",\"b\",\"c\",\"d\"]",
    ] {
        assert!(matches!(
            db.lookup(req.clone(), invalid.into()),
            Err(StoryError::InvalidRecord)
        ));
    }
    assert_eq!(visible_scene("【検".into()), "");
    assert_eq!(visible_scene("【検索】[\"鐘\"]".into()), "");
    assert!(db.commit_scene(req, "【検索】[\"鐘\"]".into()).is_err());
    assert_eq!(db.snapshot().unwrap(), state);
    let first = db
        .history(state.revision.clone(), state.turn_count, String::new())
        .unwrap();
    assert_eq!((first.len(), first[29].turn), (30, 46));
    let older = db
        .history(state.revision.clone(), 45, String::new())
        .unwrap();
    assert_eq!(older[0].turn, 45);
    let found = db.history(state.revision.clone(), 75, "鐘".into()).unwrap();
    assert_eq!(found.len(), 1);
    assert_eq!(found[0].turn, 2);
    assert_eq!(found[0].recap, "要約第2話");
    let auto = db.prepare(state.revision, "鐘を三度鳴らす".into()).unwrap();
    assert!(auto.request().input[0].content.contains("雨なら鐘を三度"));
}

#[test]
fn saved_paths_are_shared_but_never_searched_until_restored() {
    let db = fixture();
    let root = db.snapshot().unwrap();
    let book = root.world_id.clone().unwrap();
    let saved = db.checkpoint(root.revision, "直前".into()).unwrap();
    let turn = db.prepare(saved.revision, "耳を澄ます".into()).unwrap();
    let mut secret = response("暗号は青林檎", "秘密の青林檎");
    secret = secret.replace(
        "\"entries\":[]",
        r#""entries":[{"page":"果物","category":"道具","heading":"秘密","body":"青林檎"}]"#,
    );
    let state = db.commit_scene(turn, secret).unwrap();
    let saved = db.checkpoint(state.revision, "直後".into()).unwrap();
    let slots = db.checkpoints(book.clone()).unwrap();
    let count = || {
        db.lock()
            .unwrap()
            .query_row("SELECT count(*) FROM frames", [], |r| r.get::<_, u32>(0))
            .unwrap()
    };
    assert_eq!(count(), 2);
    let retry = db.rewrite(saved.revision).unwrap();
    let query = r#"【検索】["秘密","暗号"]"#;
    assert!(!format!("{:?}", db.lookup(retry.clone(), query.into()).unwrap()).contains("青林檎"));
    let fresh = db
        .commit_scene(retry, response("風の音", "誰もいない"))
        .unwrap();
    assert!(
        db.history(fresh.revision.clone(), 1, "青林檎".into())
            .unwrap()
            .is_empty()
    );
    assert_eq!(count(), 3);
    let old = db.prepare(fresh.revision.clone(), "進む".into()).unwrap();
    let loaded = db.restore(fresh.revision, slots[1].id.clone()).unwrap();
    assert_eq!(count(), 2);
    assert!(matches!(
        db.lookup(old, query.into()),
        Err(StoryError::Conflict)
    ));
    let next = db
        .prepare(loaded.revision.clone(), "秘密は？".into())
        .unwrap();
    assert!(!format!("{:?}", db.lookup(next, query.into()).unwrap()).contains("青林檎"));
    let restored = db.restore(loaded.revision, slots[0].id.clone()).unwrap();
    let next = db
        .prepare(restored.revision.clone(), "秘密は？".into())
        .unwrap();
    assert!(format!("{:?}", db.lookup(next, query.into()).unwrap()).contains("青林檎"));
    let copy = db
        .select_book(restored.revision, book.clone(), true)
        .unwrap();
    assert!(
        db.history(copy.revision.clone(), 1, "青林檎".into())
            .unwrap()
            .is_empty()
    );
    let original = db.select_book(copy.revision, book, false).unwrap();
    let reset = db.restore(original.revision, slots[1].id.clone()).unwrap();
    db.remove_checkpoint(reset.revision, slots[0].id.clone())
        .unwrap();
    assert_eq!(count(), 1);
    db.reset(db.snapshot().unwrap().revision).unwrap();
    assert_eq!(count(), 0);
}

#[test]
fn relevant_wiki_beats_large_unrelated_pages() {
    let db = fixture();
    let state = db.snapshot().unwrap();
    let mut world = state.world.unwrap();
    for i in 1..=50 {
        world.pages.push(WikiPage {
            id: format!("place{i}"),
            title: format!("宿屋{i}号"),
            category: "場所".into(),
            sections: vec![WikiSection {
                heading: "地図".into(),
                body: "西".repeat(2000) + &format!("目印{i}番"),
                links: vec![],
            }],
        });
    }
    world.timeline.summary = "宿屋49号でミナと待つ約束".into();
    let edit = db.save_world(state.revision, world).unwrap();
    let next = db.prepare(edit.revision, "宿屋50号へ".into()).unwrap();
    let first = &next.request().input[0].content;
    for key in ["ミナと待つ約束", "目印49番", "目印50番", "門番"] {
        assert!(first.contains(key));
    }
    assert!(!first.contains("目印40番"));
    assert!(first.chars().count() < 14000);
    let extra = db.lookup(next, r#"【検索】["宿屋40号"]"#.into()).unwrap();
    assert!(extra.input[0].content.contains("宿屋40号"));
}

#[test]
fn truncated_sections_are_never_replaced_by_excerpts() {
    let db = fixture();
    let state = db.snapshot().unwrap();
    let mut world = state.world.unwrap();
    let full = "長い来歴".repeat(1000) + "省略された末尾";
    world.pages[0].sections[0].body = full.clone();
    let state = db.save_world(state.revision, world).unwrap();
    let turn = db.prepare(state.revision, "歩く".into()).unwrap();
    assert!(!turn.request().input[0].content.contains("省略された末尾"));
    let update = response("歩いた", "出立").replace(
        "\"entries\":[]",
        r#""entries":[{"page":"ユキ","category":"人物","heading":"職業","body":"旅人になった"}]"#,
    );
    let played = db.commit_scene(turn, update).unwrap();
    let world = played.world.unwrap();
    assert_eq!(world.pages[0].sections[0].body, full);
    assert_eq!(world.pages[0].sections[1].body, "旅人になった");
    let retry = db.rewrite(played.revision).unwrap();
    assert!(!retry.request().input[0].content.contains("旅人になった"));
}

// Exercise the actual storage and request paths with a long synthetic fixture.
// Populate identical settings in bulk to avoid spending CI time generating 10k stories.
#[test]
fn ten_thousand_turns_keep_a_small_prompt() {
    let db = fixture();
    let state = db.snapshot().unwrap();
    let book = state.world_id.unwrap();
    {
        let mut conn = db.lock().unwrap();
        let tx = conn.transaction().unwrap();
        let frame: Vec<u8> = tx
            .query_row("SELECT payload FROM frames", [], |r| r.get(0))
            .unwrap();
        let line = "見張り台から通りを眺める。".repeat(16);
        {
            let mut scene=tx.prepare("INSERT INTO scenes(book,prompt,reply,recap) VALUES(?1,'待機する',?2,'静かな夜')").unwrap();
            let mut payload = tx.prepare("INSERT INTO frames VALUES(?1,?2)").unwrap();
            let mut turn = tx.prepare("INSERT INTO turns VALUES(?1,?2,?3)").unwrap();
            for i in 1..=10_000 {
                let text = if i == 17 {
                    "七日目の夜、灯台に青い旗を掲げる。"
                } else {
                    &line
                };
                scene.execute(params![book, text]).unwrap();
                let key = tx.last_insert_rowid();
                payload.execute(params![key, frame]).unwrap();
                turn.execute(params![book, i, key]).unwrap();
            }
        }
        tx.commit().unwrap();
    }
    let state = db.snapshot().unwrap();
    assert_eq!(state.turn_count, 10000);
    assert_eq!(state.messages.len(), 40);
    let start = std::time::Instant::now();
    let pending = db.prepare(state.revision, "灯台の約束は？".into()).unwrap();
    let elapsed = start.elapsed();
    let request = pending.request();
    let size: usize = request
        .input
        .iter()
        .map(|m| m.content.chars().count())
        .sum();
    let total: i64 = db
        .lock()
        .unwrap()
        .query_row(
            "SELECT sum(length(prompt)+length(reply)) FROM scenes",
            [],
            |r| r.get(0),
        )
        .unwrap();
    println!("10k turns: {total} history chars, {size} input chars, {elapsed:?} prepare");
    assert!(size < 5000);
    assert!(request.input[0].content.contains("青い旗"));
    let after = db
        .commit_scene(pending, response("見上げた", "灯台の下"))
        .unwrap();
    let saved = db.checkpoint(after.revision, "一万".into()).unwrap();
    let slot = db.checkpoints(book).unwrap().remove(0);
    let loaded = db.restore(saved.revision, slot.id).unwrap();
    assert_eq!(loaded.turn_count, 10001);
    assert_eq!(
        db.history(loaded.revision, 10001, "青い旗".into()).unwrap()[0].turn,
        17
    );
}
