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
fn direction_is_ephemeral_and_rewrite_keeps_only_the_performance() {
    let db = fixture();
    let prompt = "【台詞】信じてるよ。\n【行動】微笑む。\n【心の声】手紙は隠そう。";
    let turn = db
        .prepare(db.snapshot().unwrap().revision, prompt.into())
        .unwrap();
    let direct = |request, text: &str| {
        direct_scene(
            request,
            Acting::PlayerOnly,
            Mismatch::Ask,
            Narration::default(),
            text.into(),
        )
    };
    let follow = db
        .lookup(turn.clone(), r#"【検索】["手紙"]"#.into())
        .unwrap();
    for original in [turn.request(), follow] {
        let request = direct(original, "沈黙を描く");
        assert!(request.instructions.contains("内心"));
        assert_eq!(
            request.input.last().unwrap().content,
            "【今回の演出】\n沈黙を描く"
        );
        assert_eq!(request.input[request.input.len() - 2].content, prompt);
    }
    let saved = db
        .commit_scene(turn, response("相手は頷いた。", "頷いた。"))
        .unwrap();
    let retry = db.rewrite(saved.revision.clone()).unwrap();
    assert_eq!(
        direct(retry.request(), " ").input.last().unwrap().content,
        prompt
    );
    let edited = direct(retry.request(), "短く");
    assert!(edited.input.last().unwrap().content.ends_with("短く"));
    assert!(
        edited
            .input
            .iter()
            .all(|m| !m.content.contains("沈黙を描く"))
    );
    let next = db
        .prepare(saved.revision.clone(), "進む".into())
        .unwrap()
        .request();
    assert!(next.input.iter().all(|m| !m.content.contains("沈黙を描く")));
    let history = db.history(saved.revision, 1, "手紙".into()).unwrap();
    assert_eq!(history[0].prompt, prompt);
}

#[test]
fn narration_is_scoped_to_scene_requests_including_lookups_and_rewrites() {
    let db = fixture();
    let state = db.snapshot().unwrap();
    let opening = db.rewrite(state.revision.clone()).unwrap();
    let turn = db
        .prepare(state.revision.clone(), "手紙を差し出す".into())
        .unwrap();
    let lookup = db
        .lookup(turn.clone(), r#"【検索】["手紙"]"#.into())
        .unwrap();
    let style = "指先と視線で心情を描く";
    let once = "今回は手紙の文面だけを短く";
    let direct = |request, length, style: &str, direction: &str| {
        direct_scene(
            request,
            Acting::PlayerOnly,
            Mismatch::Ask,
            Narration {
                length,
                style: style.into(),
            },
            direction.into(),
        )
    };
    for original in [opening.request(), turn.request(), lookup] {
        let brisk = direct(original.clone(), SceneLength::default(), "  \n ", "");
        assert!(brisk.instructions.contains("120〜250字"));
        assert!(!brisk.instructions.contains("普段の語り口"));
        assert_eq!(brisk.input, original.input);
        let medium = direct(original.clone(), SceneLength::Balanced, style, "");
        assert!(medium.instructions.contains("400〜600字"));
        assert!(!medium.instructions.contains("120〜250字"));
        assert_eq!(medium.input.len(), original.input.len());
        let long = direct(original, SceneLength::Immersive, style, once);
        assert!(long.instructions.contains("800〜1,200字"));
        assert!(long.instructions.contains("今回の演出を優先"));
        assert!(long.instructions.contains("一切補わず"));
        assert!(!long.instructions.contains("120〜250字"));
        assert!(!long.instructions.contains(style));
        assert_eq!(long.input[0].content.matches(style).count(), 1);
        assert!(long.input.last().unwrap().content.ends_with(once));
    }
    let saved = db
        .commit_scene(turn, response("封筒を受け取る。", "手紙を渡した。"))
        .unwrap();
    for pending in [
        db.rewrite(saved.revision.clone()).unwrap(),
        db.prepare(saved.revision.clone(), "待つ".into()).unwrap(),
    ] {
        let next = direct(pending.request(), SceneLength::Immersive, style, "");
        assert!(next.input[0].content.contains(style));
        assert!(!format!("{next:?}").contains(once));
    }
    let suggestions = db.suggest(saved.revision.clone()).unwrap();
    assert!(!suggestions.instructions.contains("800〜1,200字"));
    for private in [style, once] {
        assert!(!format!("{suggestions:?}{saved:?}").contains(private));
        assert!(
            db.history(saved.revision.clone(), 1, private.into())
                .unwrap()
                .is_empty()
        );
    }
}

#[test]
fn excerpts_keep_the_active_thought_marker() {
    let db = fixture();
    let text = format!(
        "【台詞】大丈夫。【心の声】{}\n青い封蝋{}",
        "遠く".repeat(350),
        "近く".repeat(300)
    );
    let turn = db.prepare(db.snapshot().unwrap().revision, text).unwrap();
    let state = db.commit(turn, "静かな朝".into()).unwrap();
    let next = db.prepare(state.revision, "振り返る".into()).unwrap();
    let lookup = db.lookup(next, r#"【検索】["青い封蝋"]"#.into()).unwrap();
    let context = &lookup.input[0].content;
    assert!(context.contains("【心の声】…"));
    assert!(context.contains("青い封蝋"));
    assert!(!context.contains("【台詞】大丈夫"));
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
        .lookup_result(req.clone(), r#"【検索】["雨","鐘"]"#.into())
        .unwrap();
    assert_eq!(lookup.scene_hits, 1);
    let lookup = lookup.request;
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
        .lookup_result(req.clone(), r#"【検索】["存在しない言葉"]"#.into())
        .unwrap();
    assert_eq!((missing.scene_hits, missing.section_hits), (0, 0));
    let missing = missing.request;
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
            avatar: vec![],
            short_name: String::new(),
            photo: None,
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
        db.history(loaded.revision.clone(), 10001, "青い旗".into())
            .unwrap()[0]
            .turn,
        17
    );
    let start = std::time::Instant::now();
    let fork = db
        .branch_book(loaded.revision, 9_999, "別の道".into())
        .unwrap();
    println!("9999-turn branch: {:?}", start.elapsed());
    assert_eq!(fork.turn_count, 9_999);
    assert_eq!(fork.messages.len(), 40);
    assert_eq!(
        db.history(fork.revision.clone(), 10_001, "青い旗".into())
            .unwrap()[0]
            .turn,
        17
    );
    let pending = db.prepare(fork.revision, "灯台の約束は？".into()).unwrap();
    assert!(pending.request().input[0].content.contains("青い旗"));
    assert!(!pending.request().input[0].content.contains("灯台の下"));
}

#[test]
fn novel_input_survives_history_search_and_rewrite() {
    let db = fixture();
    let mut state = db.snapshot().unwrap();
    for prompt in [
        "信じてるよ",
        "「信じてるよ」",
        "（本当かな……）",
        "信じてるよ（嘘だけど）",
        "「信じてるよ」そう言って笑う。",
        "黙って窓の外を見る。",
        "\n「行く」\n微笑む。\n（待って）\n",
    ] {
        let turn = db.prepare(state.revision, prompt.into()).unwrap();
        let request = turn.request();
        assert_eq!(request.input.last().unwrap().content, prompt);
        assert!(request.instructions.contains("本人だけの心の声"));
        state = db
            .commit_scene(turn, response("彼女が頷く。", "頷いた。"))
            .unwrap();
        let history = db
            .history(state.revision.clone(), state.turn_count, String::new())
            .unwrap();
        assert_eq!(history[0].prompt, prompt);
        let retry = db.rewrite(state.revision.clone()).unwrap();
        assert_eq!(retry.request().input.last().unwrap().content, prompt);
    }
    let thought = format!(
        "「大丈夫」そう言って笑う。（{}封蝋{}）",
        "遠く".repeat(320),
        "近く".repeat(320)
    );
    let turn = db.prepare(state.revision, thought).unwrap();
    let state = db.commit(turn, "夜が明ける".into()).unwrap();
    let next = db.prepare(state.revision, "思い出す".into()).unwrap();
    let search = db.lookup(next, r#"【検索】["封蝋"]"#.into()).unwrap();
    let context = &search.input[0].content;
    assert!(!context.contains("【行動】"));
    assert!(context.contains("（…遠く") && context.contains("近く…）"));
    assert!(search.instructions.contains("共有された事実"));
}
