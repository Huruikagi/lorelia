use super::*;
#[test]
fn cadence() {
    let mut s = State::default();
    assert!(!DreamMode::Standard.due(&s, 14));
    assert!(DreamMode::Standard.due(&s, 15));
    s.breakpoint = true;
    assert!(!DreamMode::Standard.due(&s, 4));
    assert!(DreamMode::Standard.due(&s, 5));
    s.last = Some(5);
    assert!(!DreamMode::Manual.due(&s, 5));
    assert!(DreamMode::Manual.due(&s, 6));
    assert!(!DreamMode::Standard.due(&s, 9));
    assert!(DreamMode::Frequent.due(&s, 8));
    assert!(DreamMode::Relaxed.due(&s, 15));
}

use crate::{StorySnapshot, parse_world};

fn fixture() -> (Arc<StoryStore>, StorySnapshot) {
    let db = StoryStore::open(":memory:".into()).unwrap();
    let world = parse_world(
        json!({"title":"王都","setting":"城下町","player":"ミナ","situation":"夕暮れ",
        "pages":[{"title":"ミナ","category":"人物","sections":[{"heading":"職業","body":"商人"}]},
        {"title":"港","category":"場所","sections":[{"heading":"歴史","body":"古い港"}]}]})
        .to_string(),
    )
    .unwrap();
    let base = db.new_book(db.snapshot().unwrap().revision, world).unwrap();
    let p = db.prepare_opening(base.revision).unwrap();
    let s = db.commit_scene(p, scene(json!({}))).unwrap();
    (db, s)
}

fn scene(fields: serde_json::Value) -> String {
    let mut body = json!({"at":"0042-04-01 11:00","summary":"街角","recap":"春の約束","rules":[],"entries":[]});
    body.as_object_mut()
        .unwrap()
        .extend(fields.as_object().unwrap().clone());
    format!("灯が揺れた。\n【記録】\n{body}")
}
fn plan(db: &StoryStore, s: &StorySnapshot) -> Arc<DreamPlan> {
    db.plan_dream(s.revision.clone(), DreamMode::Manual)
        .unwrap()
        .unwrap()
}
fn next(db: &StoryStore, s: &StorySnapshot, prompt: &str) -> Arc<crate::PendingTurn> {
    db.prepare(s.revision.clone(), prompt.into()).unwrap()
}
fn read(db: &StoryStore, s: &StorySnapshot) -> State {
    db.current(&s.revision, live).unwrap()
}

fn proposal() -> serde_json::Value {
    json!({"focus":["既に交わした約束を振り返る"],
        "ideas":[{"idea":"積み荷に記された紋章から故郷を知る","tags":["行商人"],"cues":["焚き火"]}],
        "secrets":[{"topic":"生い立ち","fact":"行商人は元運び屋","tags":["行商人"]}],
        "entries":[{"page":"灯台","category":"場所","heading":"起源","body":"明かりは百年前からある"}]})
}

#[test]
fn private_notes_are_selected_by_opportunity_and_only_prose_advances_them() {
    let (db, s) = fixture();
    let p = plan(&db, &s);
    assert!(p.request().input[0].content.contains("春の約束"));
    db.finish_dream(p.clone(), proposal().to_string()).unwrap();
    assert_eq!(
        db.finish_dream(p, proposal().to_string()),
        Err(StoryError::Conflict)
    );
    assert_eq!(db.snapshot().unwrap(), s);
    let suggest = format!("{:?}", db.suggest(s.revision.clone()).unwrap());
    for hidden in ["元運び屋", "振り返る", "紋章", "灯台"] {
        assert!(!suggest.contains(hidden));
    }
    let ordinary = next(&db, &s, "一人で休む");
    assert!(!ordinary.request().input[0].content.contains("紋章"));
    let p = next(&db, &s, "焚き火を囲む");
    let text = &p.request().input[0].content;
    assert!(text.contains("紋章") && text.contains("元運び屋"));
    assert!(read(&db, &s).notes[0].last_read.is_none());
    let s = db
        .commit_scene(
            p,
            scene(json!({"dreams":[{"id":1,"stage":"active","evidence":"不在の文"}]})),
        )
        .unwrap();
    assert_eq!(read(&db, &s).notes[0].last_read, Some(1));
    assert_eq!(read(&db, &s).notes[0].stage, Stage::Held);
    assert!(
        s.world
            .as_ref()
            .unwrap()
            .pages
            .iter()
            .any(|page| page.title == "灯台")
    );
    let p = next(&db, &s, "行商人と話す");
    let s = db
        .commit_scene(
            p,
            scene(json!({"dreams":[{"id":1,"stage":"hint","evidence":"灯が揺れた"}]})),
        )
        .unwrap();
    assert_eq!(read(&db, &s).notes[0].stage, Stage::Hint);
    let p = next(&db, &s, "門へ");
    assert!(p.request().input[0].content.contains("紋章"));
    let s = db
        .commit_scene(
            p,
            scene(json!({"dreams":[{"id":1,"stage":"resolved","evidence":"灯が揺れた"}]})),
        )
        .unwrap();
    assert!(
        !next(&db, &s, "焚き火").request().input[0]
            .content
            .contains("紋章")
    );
    let rewrite = db.rewrite(s.revision.clone()).unwrap();
    assert!(rewrite.request().input[0].content.contains("紋章"));
    let redone = db.commit_scene(rewrite, scene(json!({}))).unwrap();
    assert_eq!(read(&db, &redone).notes[0].stage, Stage::Hint);
}

#[test]
fn milestones_empty_results_stale_replies_and_private_facts_are_atomic() {
    let (db, mut s) = fixture();
    for _ in 0..5 {
        let p = next(&db, &s, "眠る");
        s = db
            .commit_scene(p, scene(json!({"breakpoint":true})))
            .unwrap();
    }
    let p = db
        .plan_dream(s.revision.clone(), DreamMode::Standard)
        .unwrap()
        .unwrap();
    let mut bad = proposal();
    bad["entries"][0]["body"] = json!("行商人は元運び屋");
    assert_eq!(db.finish_dream(p.clone(), bad.to_string()), Err(BAD));
    assert_eq!(db.finish_dream(p.clone(), "途中".into()), Err(BAD));
    assert!(read(&db, &s).notes.is_empty());
    let pending = next(&db, &s, "出発する");
    let moved = db.commit_scene(pending, scene(json!({}))).unwrap();
    assert_eq!(
        db.finish_dream(p, proposal().to_string()),
        Err(StoryError::Conflict)
    );
    assert!(read(&db, &moved).notes.is_empty());
    db.finish_dream(
        plan(&db, &moved),
        json!({"ideas":[],"focus":[]}).to_string(),
    )
    .unwrap();
    assert_eq!(db.snapshot().unwrap(), moved);
    assert!(
        db.plan_dream(moved.revision, DreamMode::Manual)
            .unwrap()
            .is_none()
    );
}

#[test]
fn checkpoints_forks_and_rewrites_cannot_see_later_planning() {
    let (db, s) = fixture();
    let id = s.world_id.clone().unwrap();
    let before = db.checkpoint(s.revision, "前".into()).unwrap();
    let first = db.checkpoints(id.clone()).unwrap()[0].id.clone();
    db.finish_dream(plan(&db, &before), proposal().to_string())
        .unwrap();
    let after = db.checkpoint(before.revision, "後".into()).unwrap();
    let second = db
        .checkpoints(id.clone())
        .unwrap()
        .into_iter()
        .find(|r| r.id != first)
        .unwrap()
        .id;
    let s = db
        .commit_scene(next(&db, &after, "焚き火"), scene(json!({})))
        .unwrap();
    let branch = db.branch_book(s.revision, 0, "前の道".into()).unwrap();
    assert!(
        !next(&db, &branch, "焚き火").request().input[0]
            .content
            .contains("紋章")
    );
    let main = db.select_book(branch.revision, id, false).unwrap();
    let saved = db.restore(main.revision, second).unwrap();
    assert!(
        next(&db, &saved, "焚き火").request().input[0]
            .content
            .contains("紋章")
    );
    let s = db.restore(saved.revision, first).unwrap();
    let text = &next(&db, &s, "焚き火").request().input[0].content;
    assert!(!text.contains("紋章") && !text.contains("元運び屋") && !text.contains("灯台"));
}

#[test]
fn edits_win_and_discarded_notes_are_not_selected_again() {
    let (db, s) = fixture();
    let mut world = s.world.clone().unwrap();
    let mut output = proposal();
    output["entries"] = json!([{"page":"港","id":world.pages[1].id,"heading":"歴史","category":"場所","body":"新しい港の祭り"}]);
    let late = plan(&db, &s);
    db.finish_dream(plan(&db, &s), output.to_string()).unwrap();
    world.pages[1].sections[0].body = "手書きの港の歴史".into();
    let edit = db.save_world(s.revision, world).unwrap();
    assert_eq!(
        db.finish_dream(late, output.to_string()),
        Err(StoryError::Conflict)
    );
    let s = db
        .commit_scene(next(&db, &edit, "港へ"), scene(json!({})))
        .unwrap();
    assert_eq!(s.world.as_ref().unwrap().pages[1].sections.len(), 1);
    assert_eq!(
        s.world.as_ref().unwrap().pages[1].sections[0].body,
        "手書きの港の歴史"
    );
    db.finish_dream(
        plan(&db, &s),
        json!({"ideas":[],"focus":[],"discard":[1]}).to_string(),
    )
    .unwrap();
    let p = next(&db, &s, "行商人の焚き火");
    assert!(!p.request().input[0].content.contains("紋章"));
    assert!(p.request().input[0].content.contains("元運び屋"));
}

#[test]
fn bounded_recall_of_old_threads() {
    let state = State {
        notes: (1..=10)
            .map(|id| Note {
                id,
                idea: "未確定の案".into(),
                tags: vec!["商人".into()],
                cues: vec![],
                stage: Stage::Held,
                created: 1,
                last_read: None,
            })
            .collect(),
        ..Default::default()
    };
    assert!(pick(&state, 4, "雪").is_empty());
    assert_eq!(pick(&state, 12, "雪").len(), 1);
    assert_eq!(pick(&state, 12, "商人").len(), 3);
}

#[test]
fn optional_annotations_do_not_block_play_or_expose_private_material() {
    let (db, s) = fixture();
    db.finish_dream(plan(&db, &s), proposal().to_string())
        .unwrap();
    let p = next(&db, &s, "行商人のことを聞く");
    let leaked = scene(json!({"recap":"積み荷に記された紋章から故郷を知る"}));
    assert!(matches!(
        db.commit_scene(p.clone(), leaked),
        Err(StoryError::InvalidRecord)
    ));
    assert_eq!(db.snapshot().unwrap(), s);
    let saved = db
        .commit_scene(
            p,
            scene(json!({"breakpoint":"yes","dreams":[{"id":1,"stage":"unknown"}]})),
        )
        .unwrap();
    let state = read(&db, &saved);
    assert!(!state.breakpoint);
    assert_eq!(state.notes[0].stage, Stage::Held);
    assert_eq!(state.notes[0].last_read, Some(1));
}

#[test]
fn rewrite_respects_a_manual_removal_and_revising_ideas_preserves_progress() {
    let (db, s) = fixture();
    let mut out = proposal();
    out["ideas"]
        .as_array_mut()
        .unwrap()
        .push(json!({"idea":"遠方の漁師が現れる","tags":["帆船"]}));
    db.finish_dream(plan(&db, &s), out.to_string()).unwrap();
    let s = db
        .commit_scene(next(&db, &s, "焚き火"), scene(json!({})))
        .unwrap();
    let mut world = s.world.unwrap();
    world.pages.retain(|p| p.title != "灯台");
    let edited = db.save_world(s.revision, world).unwrap();
    let rewrite = db.rewrite(edited.revision).unwrap();
    let s = db
        .commit_scene(
            rewrite,
            scene(json!({
                "dreams":[{"id":1,"stage":"hint","evidence":"灯が揺れた"}]
            })),
        )
        .unwrap();
    assert!(
        !s.world
            .as_ref()
            .unwrap()
            .pages
            .iter()
            .any(|p| p.title == "灯台")
    );
    let change = json!({"focus":[],"ideas":[{"id":1,"idea":"漁師に紋章を見せる機会","tags":["漁師"]}],"discard":[2]});
    db.finish_dream(plan(&db, &s), change.to_string()).unwrap();
    let state = read(&db, &s);
    assert_eq!(state.notes[0].created, 0);
    assert_eq!(state.notes[0].last_read, Some(1));
    assert_eq!(state.notes[0].stage, Stage::Hint);
    let text = &next(&db, &s, "帆船").request().input[0].content;
    assert!(text.contains("漁師に紋章"));
    assert!(!text.contains("遠方の漁師"));
}
