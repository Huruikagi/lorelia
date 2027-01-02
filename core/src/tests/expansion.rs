use super::*;
use serde_json::json;

fn sample() -> serde_json::Value {
    json!({
        "pages":[
            {"title":"朝市","category":"場所","sections":[{"heading":"店","body":"[[蒼い帆の船長]]が出店する。"}]},
            {"title":"蒼い帆の船長","category":"人物","short_name":"船長","sections":[{"heading":"商い","body":"[[朝市]]で本を売る。"}]}
        ],
        "additions":[
            {"id":"hero","heading":"来歴","body":"休日は[[朝市]]を手伝う。"},
            {"id":"guest","heading":"仕事","body":"[[蒼い帆の船長]]から古書を仕入れる。"}
        ]
    })
}

#[test]
fn deepening_only_appends_and_connects_the_preview() {
    let mut w = world();
    w.notes = "手書きの覚え書き".into();
    let hero = &mut w.pages[0];
    hero.short_name = "手動の愛称".into();
    hero.photo = Some(uuid::Uuid::new_v4().to_string());
    hero.sections[0].body = "  [[旧名]]との約束。 ".into();
    hero.sections[0].links.push(WikiLink {
        label: "旧名".into(),
        target: "guest".into(),
    });
    let mode = ExpansionMode::Focus { id: "hero".into() };
    let plan = plan_expansion(
        w.clone(),
        mode.clone(),
        vec![
            "古い場面".into(),
            "一".into(),
            "二".into(),
            "北門に着いた。".into(),
        ],
    )
    .unwrap();
    assert!(plan.instructions.contains("hero"));
    let context = &plan.input[0].content;
    assert!(context.contains("北門に着いた。") && context.contains("との約束"));
    assert!(!context.contains("古い場面") && !context.contains("手動の愛称"));
    assert!(!context.contains(w.pages[0].photo.as_ref().unwrap()));
    let proposal = parse_expansion(sample().to_string(), w.clone(), mode).unwrap();
    let after = proposal.world;
    assert_eq!(after.player, w.player);
    assert_eq!(after.notes, w.notes);
    assert_eq!(after.timeline, w.timeline);
    assert_eq!(proposal.focus.as_deref(), Some("hero"));
    assert_eq!(proposal.additions.len(), 2);
    let hero = &after.pages[0];
    assert_eq!(hero.short_name, w.pages[0].short_name);
    assert_eq!(hero.photo, w.pages[0].photo);
    let section = &hero.sections[0];
    assert_eq!(
        section.body,
        "  [[旧名]]との約束。 \n\n休日は[[朝市]]を手伝う。"
    );
    assert_eq!(section.links[0].target, "guest");
    assert_eq!(section.links[1].target, after.pages[2].id);
    assert_eq!(after.pages[1].sections[1].heading, "仕事");
    assert_eq!(
        after.pages[2].sections[0].links[0].target,
        after.pages[3].id
    );
    assert_eq!(after.pages[3].short_name, "船長");
    assert!(!after.pages[3].avatar.is_empty());
    let another = plan_expansion(after.clone(), ExpansionMode::Broaden, vec![]).unwrap();
    assert!(another.input[0].content.contains("蒼い帆の船長"));
    assert!(parse_expansion(sample().to_string(), after, ExpansionMode::Broaden).is_err());
}

#[test]
fn expansion_rejects_replacements_duplicates_and_invalid_targets() {
    let mut w = world();
    w.pages[0].sections[0].body = "編集中の歴史".into();
    let rejected = |value: serde_json::Value| {
        assert!(parse_expansion(value.to_string(), w.clone(), ExpansionMode::Broaden).is_err());
    };
    rejected(json!({"pages":[]}));
    for (pointer, value) in [
        ("/pages/1/title", json!(" 見習い　")),
        ("/pages/1/title", json!("朝 市")),
        ("/additions/0/id", json!("missing")),
        ("/additions/0/body", json!("編集中の歴史と追記")),
        ("/additions/0/body", json!("文".repeat(8000))),
        ("/pages/1/sections/0/body", json!("  ")),
    ] {
        let mut data = sample();
        *data.pointer_mut(pointer).unwrap() = value;
        rejected(data);
    }
    let mut replacement = sample();
    replacement["pages"][1]["id"] = json!("hero");
    rejected(replacement);
    let mut clock = sample();
    clock["timeline"] = json!({});
    rejected(clock);
    let mut duplicate = sample();
    duplicate["additions"][1] = json!({"id":"hero","heading":"来歴","body":"別の追記"});
    rejected(duplicate);
    let first = w.pages[0].sections[0].clone();
    w.pages[0].sections.push(first);
    assert!(parse_expansion(sample().to_string(), w, ExpansionMode::Broaden).is_err());
}

#[test]
fn ai_focus_and_links_cannot_impersonate_an_ambiguous_page() {
    let mut w = world();
    w.pages[1].title = w.pages[0].title.clone();
    let mut draft = sample();
    draft["focus"] = json!("guest");
    draft["pages"][0]["sections"][0] = json!({"heading":"縁","body":"[[見習い]]がいる。","links":[{"label":"見習い","target":"hero"}]});
    let out = parse_expansion(draft.to_string(), w.clone(), ExpansionMode::Deepen).unwrap();
    assert_eq!(out.focus.as_deref(), Some("guest"));
    assert!(out.world.pages[2].sections[0].links[0].target.is_empty());
    assert!(
        parse_expansion(
            draft.to_string(),
            w.clone(),
            ExpansionMode::Focus { id: "hero".into() }
        )
        .is_err()
    );
    draft["additions"] = json!([]);
    assert!(parse_expansion(draft.to_string(), w.clone(), ExpansionMode::Deepen).is_err());
    assert!(
        plan_expansion(
            w,
            ExpansionMode::Focus {
                id: "absent".into()
            },
            vec![]
        )
        .is_err()
    );
}

#[test]
fn expansion_respects_the_last_slot_before_and_after_generation() {
    let mut w = world();
    while w.pages.len() < wiki_page_limit() as usize - 1 {
        let mut page = w.pages[1].clone();
        page.id = format!("id-{}", w.pages.len());
        page.title = page.id.clone();
        w.pages.push(page);
    }
    let plan = plan_expansion(w.clone(), ExpansionMode::Broaden, vec![]).unwrap();
    assert!(plan.instructions.contains("上限1ページ"));
    assert!(parse_expansion(sample().to_string(), w.clone(), ExpansionMode::Broaden).is_err());
    let one = json!({"pages":[sample()["pages"][0]]}).to_string();
    let full = parse_expansion(one.clone(), w, ExpansionMode::Broaden)
        .unwrap()
        .world;
    assert_eq!(full.pages.len(), 256);
    assert!(plan_expansion(full.clone(), ExpansionMode::Broaden, vec![]).is_err());
    assert!(parse_expansion(one, full, ExpansionMode::Broaden).is_err());
}

#[test]
fn ai_selected_focus_can_be_connected_from_a_new_page() {
    let w = world();
    let mode = ExpansionMode::Deepen;
    let plan = plan_expansion(w.clone(), mode.clone(), vec![]).unwrap();
    assert!(!plan.instructions.contains(r#""focus":null"#));
    let mut data = json!({
        "focus":"guest",
        "pages":[{"title":"荷車","category":"道具","sections":[{"heading":"持ち主","body":"[[親しい行商人]]が使う。"}]}]
    });
    let proposal = parse_expansion(data.to_string(), w.clone(), mode.clone()).unwrap();
    assert_eq!(proposal.focus.as_deref(), Some("guest"));
    assert!(proposal.additions.is_empty());
    assert_eq!(proposal.world.pages[2].sections[0].links[0].target, "guest");
    data["focus"] = json!("hero");
    assert!(parse_expansion(data.to_string(), w.clone(), mode).is_err());
    data["focus"] = json!(null);
    for i in 0..6 {
        let mut page = data["pages"][0].clone();
        page["title"] = json!(format!("荷車{i}"));
        data["pages"].as_array_mut().unwrap().push(page);
    }
    assert!(parse_expansion(data.to_string(), w, ExpansionMode::Broaden).is_err());
}
