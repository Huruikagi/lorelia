use super::*;
use serde_json::json;
use std::sync::Arc;

fn gate() -> RuleChange {
    RuleChange {
        topic: "北門".into(),
        previous: "日没で閉門".into(),
        next: "常時開放".into(),
        decided: "0042-03-31 18:30".into(),
        starts: "0042-04-01 00:00".into(),
    }
}

fn opening() -> String {
    let data = json!({
        "at":"0042-03-31 18:30","summary":"ミナと北門にいる。塔で再会を約束。",
        "entries":[
            {"page":"ミナ","category":"人物","heading":"人間関係","body":"旅人と[[鐘の塔]]で再会の約束をした"},
            {"page":"鐘の塔","category":"場所","heading":"地理","body":"北門から西へ三里"},
            {"page":"ミナ","category":"人物","heading":"来歴","body":"元は北門の衛兵。"}
        ],
        "rules":[gate()]
    });
    format!("「明日から門が開くよ」\n【記録】\n{data}")
}

fn next(at: &str) -> String {
    format!(
        "別の場面\n【記録】\n{}",
        json!({"at":at,"summary":"翌日の夜","entries":[],"rules":[]})
    )
}

fn prepared() -> (tempfile::TempDir, Arc<StoryStore>, StorySnapshot) {
    let dir = tempfile::tempdir().unwrap();
    let path = dir.path().join("test.db");
    let db = StoryStore::open(path.to_str().unwrap().into()).unwrap();
    let world=parse_world(r#"{"title":"北門","player":"ミナ","setting":"王都","situation":"夕暮れ",
        "timeline":{"at":"0042-03-31 18:00","rules":[]},
        "pages":[{"title":"ミナ","category":"人物","sections":[{"heading":"来歴","body":"門番"},{"heading":"特徴","body":"長い髪"}]}]}"#.into()).unwrap();
    let draft = db.new_book(db.snapshot().unwrap().revision, world).unwrap();
    (dir, db, draft)
}

#[test]
fn table_versions_follow_the_scene_path_and_only_successful_rolls_commit() {
    const CREATE: &str = r#"【ダイス】{"reason":"遭遇","table":"北の森","usage":"森に入る時","dice":"1d100","outcomes":[{"max":40,"result":"盗賊"},{"max":100,"result":"狼"}]}"#;
    const USE: &str = r#"【ダイス】{"reason":"再訪","table":"北の森"}"#;
    let update = CREATE
        .replace("盗賊", "旅人")
        .replace(r#""reason":"#, r#""change":"盗賊団の壊滅","reason":"#);
    let (dir, db, draft) = prepared();
    let first = db.prepare_opening(draft.revision.clone()).unwrap();
    db.prepare_tables(first.clone()).unwrap();
    let arm = |p: &PendingTurn| p.chance_request(p.request(), Chance::Standard);
    let off = first.chance_request(first.request(), Chance::Off);
    assert!(!off.instructions.contains("【ダイス】"));
    assert!(first.roll_dice(off, CREATE.into()).is_err());
    first.roll_dice(arm(&first), CREATE.into()).unwrap();
    assert!(first.roll_dice(arm(&first), CREATE.into()).is_err());
    assert!(db.commit_scene(first.clone(), "不正".into()).is_err());
    assert_eq!(db.snapshot().unwrap(), draft);
    let start = db.commit_scene(first, opening()).unwrap();
    let original = db
        .record_at(start.revision.clone(), 0)
        .unwrap()
        .roll
        .unwrap();
    let book = start.world_id.clone().unwrap();
    let saved = db.checkpoint(start.revision, "旧表".into()).unwrap();
    let checkpoint = db.checkpoints(book.clone()).unwrap()[0].id.clone();
    let prepare = |state: &StorySnapshot| {
        let p = db
            .prepare(state.revision.clone(), "北の森に入る".into())
            .unwrap();
        db.prepare_tables(p.clone()).unwrap();
        p
    };
    let discarded = prepare(&saved);
    assert!(arm(&discarded).input[0].content.contains("森に入る時"));
    assert!(!arm(&discarded).input[0].content.contains("盗賊"));
    assert!(discarded.roll_dice(arm(&discarded), CREATE.into()).is_err());
    discarded
        .roll_dice(arm(&discarded), update.clone())
        .unwrap();
    drop(discarded);
    let reuse = prepare(&saved);
    reuse.roll_dice(arm(&reuse), USE.into()).unwrap();
    let again = db.commit_scene(reuse, next("0042-04-01 18:30")).unwrap();
    let reused = db
        .record_at(again.revision.clone(), 1)
        .unwrap()
        .roll
        .unwrap();
    assert_eq!(reused.outcomes, original.outcomes);
    assert!(!reused.table.unwrap().created);
    let change = prepare(&again);
    change.roll_dice(arm(&change), update.clone()).unwrap();
    assert!(change.roll_dice(arm(&change), USE.into()).is_err());
    let revised = db.commit_scene(change, next("0042-04-02 18:30")).unwrap();
    let current = db
        .record_at(revised.revision.clone(), 2)
        .unwrap()
        .roll
        .unwrap();
    assert_eq!(current.outcomes[0].result, "旅人");
    assert_eq!(
        db.record_at(revised.revision.clone(), 0)
            .unwrap()
            .roll
            .unwrap(),
        original
    );
    let replace = db.rewrite(revised.revision.clone()).unwrap();
    db.prepare_tables(replace.clone()).unwrap();
    replace.roll_dice(arm(&replace), USE.into()).unwrap();
    assert_eq!(
        replace.roll.lock().unwrap().as_ref().unwrap().outcomes,
        original.outcomes
    );
    let branch = db.branch_book(revised.revision, 2, "分岐".into()).unwrap();
    let p = prepare(&branch);
    p.roll_dice(arm(&p), USE.into()).unwrap();
    assert_eq!(
        p.roll.lock().unwrap().as_ref().unwrap().outcomes,
        current.outcomes
    );
    let other = db.new_book(branch.revision, branch.world.unwrap()).unwrap();
    let independent = db.prepare_opening(other.revision.clone()).unwrap();
    db.prepare_tables(independent.clone()).unwrap();
    assert!(
        independent
            .roll_dice(arm(&independent), USE.into())
            .is_err()
    );
    independent
        .roll_dice(arm(&independent), CREATE.replace("盗賊", "騎士"))
        .unwrap();
    let other = db
        .commit_scene(independent, next("0042-04-03 18:30"))
        .unwrap();
    let source = db.select_book(other.revision, book, false).unwrap();
    let restored = db.restore(source.revision, checkpoint).unwrap();
    let p = prepare(&restored);
    p.roll_dice(arm(&p), USE.into()).unwrap();
    assert_eq!(
        p.roll.lock().unwrap().as_ref().unwrap().outcomes,
        original.outcomes
    );
    let reopened = StoryStore::open(dir.path().join("test.db").to_str().unwrap().into()).unwrap();
    assert_eq!(
        reopened
            .record_at(restored.revision, 0)
            .unwrap()
            .roll
            .unwrap(),
        original
    );
}

#[test]
fn dates_and_multiple_rule_changes() {
    assert!(valid_time("2000-02-29 23:59"));
    for bad in [
        "0000-01-01 00:00",
        "1900-02-29 01:02",
        "2024-11-31 00:00",
        "2024-01-01 24:00",
        "2024-04-01 20:60",
        "翌月",
        "0001-3-5 1:01",
    ] {
        assert!(!valid_time(bad));
    }
    let second = RuleChange {
        starts: "0042-05-01 06:00".into(),
        previous: "常時開放".into(),
        next: "通行禁止".into(),
        ..gate()
    };
    for (at, active) in [
        ("0042-03-31 23:59", "日没で閉門"),
        ("0042-04-01 00:00", "常時開放"),
        ("0042-04-01 21:00", "常時開放"),
        ("0042-05-01 05:59", "常時開放"),
        ("0042-05-01 06:00", "通行禁止"),
    ] {
        let timeline = Timeline {
            at: at.into(),
            rules: vec![second.clone(), gate()],
            ..Timeline::default()
        };
        assert!(valid_timeline(timeline.clone()));
        assert_eq!(active_rules(timeline)[0].text, active);
    }
    let mut duplicate = Timeline {
        at: "0042-03-31 18:30".into(),
        rules: vec![gate(), gate()],
        ..Timeline::default()
    };
    assert!(!valid_timeline(duplicate.clone()));
    duplicate.rules.pop();
    duplicate.rules[0].starts = "0042-03-30 01:00".into();
    assert!(!valid_timeline(duplicate));
}

#[test]
fn era_and_new_year_survive_rewrite_copy_and_reload() {
    let (dir, db, draft) = prepared();
    let base = draft.world.unwrap();
    assert_eq!(base.timeline.era, "");
    assert!(!base.encode().unwrap().contains("\"era\""));
    assert_eq!(story_date("2026-01-01 07:30", ""), "2026年1月1日 07:30");
    assert_eq!(
        story_date("0318-12-31 23:59", "星航暦"),
        "星航暦318年12月31日 23:59"
    );
    let mut data = serde_json::to_value(base).unwrap();
    data["timeline"] = json!({
        "at":"0318-12-31 23:59", "era":"星航暦",
        "rules":[{"topic":"門","previous":"閉門","next":"開門",
                  "decided":"0318-12-31 22:00","starts":"0319-01-01 00:00"}]
    });
    let world = parse_created_world(data.to_string(), EraMode::Named).unwrap();
    let plain = parse_created_world(data.to_string(), EraMode::Plain).unwrap();
    assert_eq!(plain.timeline.era, "");
    assert_eq!(plain.timeline.rules, world.timeline.rules);
    assert_eq!(active_rules(world.timeline.clone())[0].text, "閉門");
    let draft = db.new_book(draft.revision, world.clone()).unwrap();
    let pending = db.prepare_opening(draft.revision).unwrap();
    assert!(pending.request().input[0].content.contains("星航暦"));
    let initial = db.commit_scene(pending, next("0319-01-01 00:00")).unwrap();
    let redo = db.rewrite(initial.revision).unwrap();
    let state = db.commit_scene(redo, next("0319-01-01 00:01")).unwrap();
    let reopened = StoryStore::open(dir.path().join("test.db").to_str().unwrap().into()).unwrap();
    let timeline = reopened.snapshot().unwrap().world.unwrap().timeline;
    assert_eq!(
        story_date(&timeline.at, &timeline.era),
        "星航暦319年1月1日 00:01"
    );
    assert_eq!(active_rules(timeline)[0].text, "開門");
    let copy = reopened
        .select_book(state.revision, state.world_id.unwrap(), true)
        .unwrap();
    assert_eq!(copy.world, Some(world));
    data["timeline"]["era"] = json!("");
    assert!(parse_created_world(data.to_string(), EraMode::Named).is_err());
    data["timeline"] = json!({});
    assert!(parse_created_world(data.to_string(), EraMode::Automatic).is_err());
    assert!(parse_world(data.to_string()).is_ok());
}

#[test]
fn preview_never_leaks_partial_metadata() {
    for tail in [
        "",
        "【",
        "【記",
        "【記録",
        "【記録】",
        "【記録】\n{",
        "【記録】記録だけの秘密",
    ] {
        assert_eq!(visible_scene(format!("こんばんは{tail}")), "こんばんは");
    }
    assert_eq!(visible_scene("花【赤】と月".into()), "花【赤】と月");
}

#[test]
fn opening_updates_and_switches_rules_across_reload() {
    let (dir, db, draft) = prepared();
    let pending = db.prepare_opening(draft.revision).unwrap();
    let start = db.commit_scene(pending, opening()).unwrap();
    assert_eq!(start.opening.as_deref(), Some("「明日から門が開くよ」"));
    let frame = db.record_at(start.revision.clone(), 0).unwrap();
    assert_eq!(Some(frame.before), draft.world);
    assert_eq!(Some(frame.after.clone()), start.world);
    assert_eq!(frame.after.pages.len(), 2);
    assert_eq!(frame.after.pages[0].sections[0].body, "元は北門の衛兵。");
    assert_eq!(frame.after.pages[0].sections[1].body, "長い髪");
    assert_eq!(
        frame.after.pages[0].sections[2].links[0].target,
        frame.after.pages[1].id
    );
    let saved = db.checkpoint(start.revision, "閉門中".into()).unwrap();
    let id = saved.world_id.clone().unwrap();
    let turn = db.prepare(saved.revision, "明日の夜に来る".into()).unwrap();
    assert!(
        turn.request().input[0]
            .content
            .contains("・北門　日没で閉門")
    );
    assert!(turn.request().input[0].content.contains("塔で再会"));
    let changed = db.commit_scene(turn, next("0042-04-01 20:00")).unwrap();
    let reopened = StoryStore::open(dir.path().join("test.db").to_str().unwrap().into()).unwrap();
    assert_eq!(reopened.snapshot().unwrap(), changed);
    let suggestion = reopened.suggest(changed.revision.clone()).unwrap();
    assert!(suggestion.input[0].content.contains("・北門　常時開放"));
    assert_eq!(suggestion.input[3].content, "別の場面");
    let slot = db.checkpoints(id.clone()).unwrap().remove(0);
    let loaded = db.restore(changed.revision, slot.id).unwrap();
    assert_eq!(loaded.world, start.world);
    assert_eq!(
        db.record_at(loaded.revision.clone(), 0).unwrap().after,
        frame.after
    );
    let copy = db.select_book(loaded.revision, id, true).unwrap();
    assert_eq!(copy.world, draft.world);
}

#[test]
fn invalid_cancelled_failed_and_late_updates_do_not_leak() {
    let (_dir, db, draft) = prepared();
    let pending = db.prepare_opening(draft.revision.clone()).unwrap();
    let good = opening();
    for bad in [
        "本文のみ".into(),
        "本文【記録】{".into(),
        good.replace("0042-04-01", "0042-04-31"),
        good.replace("0042-03-31 18:30", "0042-03-31 17:00"),
        good.replace("来歴", "人間関係"),
        good.replace("「明日から門が開くよ」", "【確認】どうしますか？"),
        good.replace("0042-04-01 00:00", "0042-03-01 00:00"),
    ] {
        assert_eq!(
            db.commit_scene(pending.clone(), bad),
            Err(StoryError::InvalidRecord)
        );
        assert_eq!(db.snapshot().unwrap(), draft);
    }
    db.lock().unwrap().execute_batch("CREATE TEMP TRIGGER fail BEFORE UPDATE OF world ON books BEGIN SELECT RAISE(ABORT,'disk full'); END;").unwrap();
    assert_eq!(
        db.commit_scene(pending.clone(), good.clone()),
        Err(StoryError::Storage)
    );
    assert_eq!(db.snapshot().unwrap(), draft);
    db.lock()
        .unwrap()
        .execute_batch("DROP TRIGGER fail")
        .unwrap();
    let empty = db.reset(draft.revision).unwrap();
    assert_eq!(db.commit_scene(pending, good), Err(StoryError::Conflict));
    assert_eq!(db.snapshot().unwrap(), empty);
}

#[test]
fn replay_discards_only_last_automatic_changes() {
    let (_dir, db, draft) = prepared();
    let initial = db.prepare_opening(draft.revision).unwrap();
    let start = db.commit_scene(initial, opening()).unwrap();
    let retry = db.rewrite(start.revision.clone()).unwrap();
    assert!(!retry.request().input[0].content.contains("鐘の塔"));
    assert_eq!(db.snapshot().unwrap(), start);
    let clean = db.commit_scene(retry, next("0042-03-31 18:05")).unwrap();
    let turn = db.prepare(clean.revision, "誰かいますか".into()).unwrap();
    let played = db.commit_scene(turn, opening()).unwrap();
    let mut edit = played.world.unwrap();
    edit.notes = "私のメモ".into();
    edit.pages[0].sections[1].body = "短い髪".into();
    let edited = db.save_world(played.revision, edit).unwrap();
    let retry = db.rewrite(edited.revision).unwrap();
    let request = retry.request();
    assert_eq!(request.input.last().unwrap().content, "誰かいますか");
    let text = &request.input[0].content;
    for value in ["私のメモ", "短い髪", "門番"] {
        assert!(text.contains(value));
    }
    for value in ["再会", "鐘の塔", "常時開放", "元は北門"] {
        assert!(!text.contains(value));
    }
    let replaced = db.commit_scene(retry, next("0042-03-31 18:11")).unwrap();
    let world = replaced.world.unwrap();
    assert_eq!(world.pages.len(), 1);
    assert!(world.timeline.rules.is_empty());
    assert_eq!(world.pages[0].sections[1].body, "短い髪");
    assert_eq!(replaced.messages.len(), 2);
}

#[test]
fn rewrite_preserves_manual_decision_and_deleted_sections() {
    let (_dir, db, draft) = prepared();
    let initial = db.prepare_opening(draft.revision).unwrap();
    let start = db.commit_scene(initial, opening()).unwrap();
    let mut edit = start.world.unwrap();
    edit.pages[0].sections.retain(|s| s.heading == "人間関係");
    edit.timeline.rules[0].next = "許可制".into();
    let edited = db.save_world(start.revision, edit).unwrap();
    let retry = db.rewrite(edited.revision).unwrap();
    let clean = db.commit_scene(retry, next("0042-03-31 18:31")).unwrap();
    let world = clean.world.unwrap();
    assert_eq!(world.timeline.rules[0].next, "許可制");
    assert_eq!(world.pages[0].sections.len(), 1);
    assert!(world.pages[0].sections[0].body.is_empty());
}

fn roadside() -> String {
    let record = json!({"at":"0042-03-31 18:30","summary":"門前","entries":[],"rules":[],
        "mobs":{"ミナ":"スライム","ゴブリンA":"ゴブリン","ゴブリンB":"ゴブリン","旅の客":"魔女","未登場":"ドラゴン"}});
    format!(
        "ミナ「誰？」\nゴブリンA「俺だ」\nゴブリンB：「俺も」\nゴブリンC「ぼくも」\n旅の客「えっ」\n「……」\n【記録】\n{record}"
    )
}

#[test]
fn mobs_are_independent_local_and_stable() {
    let (dir, db, state) = prepared();
    let pending = db.prepare_opening(state.revision).unwrap();
    assert!(pending.request().instructions.contains("mobs"));
    let opened = db.commit_scene(pending, roadside()).unwrap();
    let mut w = opened.world.unwrap();
    assert_eq!(w.pages.len(), 1);
    assert_eq!(w.mobs.len(), 4);
    assert_eq!(w.mobs[0].parts, mob::named("ゴブリン").unwrap());
    assert_eq!(w.mobs[1].parts, [0, 1, 7, 3, 9, 0]);
    assert_eq!(w.mobs[2].parts, [0, 2, 4, 5, 10, 0]);
    assert_eq!(w.mobs[3].parts, mob::named("魔女").unwrap());
    assert!(!w.context().unwrap().contains("mobs"));
    let original = w.clone();
    let saved = db.checkpoint(opened.revision, "登場時".into()).unwrap();
    let slot = db.checkpoints(saved.world_id.clone().unwrap()).unwrap()[0]
        .id
        .clone();
    w.mobs[0].parts[1] = 3;
    let edited = db.save_world(saved.revision, w.clone()).unwrap();
    let reopened = StoryStore::open(dir.path().join("test.db").to_str().unwrap().into()).unwrap();
    assert_eq!(reopened.snapshot().unwrap().world, Some(w.clone()));
    let pending = reopened.prepare(edited.revision, "挨拶".into()).unwrap();
    let result = reopened
        .commit_scene(
            pending,
            roadside().replace("\"ゴブリンA\":\"ゴブリン\"", "\"ゴブリンA\":\"ドラゴン\""),
        )
        .unwrap();
    assert_eq!(result.world.unwrap().mobs, w.mobs);
    assert_eq!(
        reopened
            .record_at(result.revision.clone(), 1)
            .unwrap()
            .before
            .mobs,
        w.mobs
    );
    assert_eq!(
        reopened
            .restore(result.revision, slot)
            .unwrap()
            .world
            .unwrap()
            .mobs,
        original.mobs
    );
}

#[test]
fn rewrite_drops_only_unedited_new_mobs() {
    let (_dir, db, state) = prepared();
    let opened = db
        .commit_scene(db.prepare_opening(state.revision).unwrap(), roadside())
        .unwrap();
    let mut w = opened.world.unwrap();
    w.mobs[0].parts[2] = 5;
    let changed = db.save_world(opened.revision, w.clone()).unwrap();
    let redone = db
        .commit_scene(
            db.rewrite(changed.revision).unwrap(),
            next("0042-03-31 18:20"),
        )
        .unwrap();
    assert_eq!(redone.world.unwrap().mobs, w.mobs[..1]);
}

#[test]
fn mob_designs_render_and_reject_bad_indices() {
    for s in mob_styles() {
        let png = avatar_png(s.parts.clone(), 120).unwrap();
        for i in 1..=if s.has_hair { 5 } else { 4 } {
            let mut p = s.parts.clone();
            p[i] = (p[i] + 1) % 20;
            assert_ne!(png, avatar_png(p, 120).unwrap(), "{} {i}", s.name);
        }
    }
    assert!(avatar_png(vec![99, 0, 0, 0, 0, 0], 120).is_none());
    assert!(avatar_png(vec![0, 20, 0, 0, 0, 0], 120).is_none());
    assert!(speaker_label("ゴブリン「行く」と答える。".into()).is_none());
    assert!(speaker_label("「行く」".into()).is_none());
    assert_eq!(
        speaker_label(" ゴブリンA ：「行く」".into()).as_deref(),
        Some("ゴブリンA")
    );
    let world=parse_world(r#"{"title":"森","player":"甲","setting":"森","situation":"昼",
        "pages":[{"title":"甲","category":"人物","avatar":"ゴブリン","sections":[{"heading":"来歴","body":"森の民"}]},
        {"title":"乙","category":"人物","avatar":"ゴブリン","sections":[{"heading":"来歴","body":"森の民"}]}]}"#.into()).unwrap();
    assert_ne!(world.pages[0].avatar, world.pages[1].avatar);
    assert_eq!(world.pages[1].avatar, [0, 1, 7, 3, 9, 0]);
}
