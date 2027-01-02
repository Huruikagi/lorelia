use super::*;
use serde_json::{Value, json};
use std::sync::Arc;

fn open(dir: &tempfile::TempDir) -> Arc<StoryStore> {
    StoryStore::open(dir.path().join("people.db").to_str().unwrap().into()).unwrap()
}
fn scene(body: &str, fields: Value) -> String {
    let mut data = json!({"at":"0042-01-01 18:00","summary":"王都","entries":[],"rules":[]});
    data.as_object_mut()
        .unwrap()
        .extend(fields.as_object().unwrap().clone());
    format!("{body}\n【記録】\n{data}")
}
fn start(db: &StoryStore) -> StorySnapshot {
    let pages:Vec<_>=["ユキ","リゼ","門番","ルカ"].iter().map(|title|
        json!({"title":title,"category":"人物","sections":[{"heading":"出身","body":"王都"}]})).collect();
    let world = parse_world(
        json!({"title":"旅","setting":"春","player":"ユキ","situation":"王都","pages":pages})
            .to_string(),
    )
    .unwrap();
    let draft = db.new_book(db.snapshot().unwrap().revision, world).unwrap();
    let opening = db.prepare_opening(draft.revision).unwrap();
    db.commit_scene(opening,scene("リゼにだけ目的を明かした。門番が別の話を聞いた。",json!({
        "knowledge":[
            {"person":"リゼ","topic":"行先","kind":"伝聞","belief":"北の砦に向かう","source":"本人から聞いた","place":"酒場","evidence":"リゼにだけ目的を明かした"},
            {"person":"門番","topic":"行先","kind":"誤解","belief":"南の港に向かう","source":"リゼから聞いた","evidence":"門番が別の話を聞いた"}
        ],
        "milestones":[{"person":"リゼ","summary":"旅の目的を打ち明けた","relation":"相談相手","evidence":"リゼにだけ目的を明かした"}]
    }))).unwrap()
}

fn moments(db: &StoryStore, s: &StorySnapshot, i: usize, through: u32) -> Vec<SharedMoment> {
    let w = s.world.as_ref().unwrap();
    db.shared_moments(
        s.revision.clone(),
        w.player.clone(),
        w.pages[i].id.clone(),
        through,
    )
    .unwrap()
}

fn context(db: &StoryStore, s: &StorySnapshot) -> String {
    db.prepare(s.revision.clone(), "リゼと門番の行先".into())
        .unwrap()
        .request()
        .input[0]
        .content
        .clone()
}

fn bonds(db: &StoryStore, s: &StorySnapshot, through: u32) -> Vec<PublicBond> {
    db.public_bonds(
        s.revision.clone(),
        s.world.as_ref().unwrap().player.clone(),
        through,
    )
    .unwrap()
}

#[test]
fn only_explicit_bound_person_lines_form_edges() {
    let dir = tempfile::tempdir().unwrap();
    let db = open(&dir);
    let mut w = start(&db).world.unwrap();
    w.pages[0].sections[0].body = "→ [[リゼ]]：同じ場所".into();
    let lines = "昨日[[ユキ]]に会った。\n[[ユキ]]と同席\n→ [[ルカ]]：\n→ [[ルカ]]：[[ユキ]]の友人\n↔ [[リゼ]]：自分\n← [[門番]]：指揮する\n↔ [[ユキ]]：旅仲間\n→ [[ルカ]]: 片思い";
    w.pages[1].sections.push(WikiSection {
        heading: "人間関係".into(),
        body: lines.into(),
        links: vec![],
    });
    w.pages[0].sections.push(WikiSection {
        heading: "人間関係".into(),
        body: "↔ [[リゼ]]：旅仲間".into(),
        links: vec![],
    });
    w.bind_links();
    let edges = person_relations(w.clone());
    assert_eq!(edges.len(), 3);
    assert!(edges[0].mutual);
    assert_eq!(edges[1].source, w.pages[2].id);
    assert_eq!(edges[1].target, w.pages[1].id);
    assert_eq!(edges[2].target, w.pages[3].id);
    assert_eq!(edges[2].label, "片思い");
    w.pages[2].title = "ルカ".into();
    w.bind_links();
    assert_eq!(person_relations(w.clone()), edges);
    w.pages[2].category = "場所".into();
    w.pages.remove(3);
    w.bind_links();
    assert_eq!(person_relations(w.clone()).len(), 1);
    w.pages[1].sections[1].links.clear();
    w.pages[2].category = PERSON.into();
    w.pages[2].title = "ユキ".into();
    w.pages[0].sections.pop();
    w.bind_links();
    assert!(person_relations(w).is_empty());
}

#[test]
fn public_map_follows_scene_changes_edits_and_restore() {
    let dir = tempfile::tempdir().unwrap();
    let db = open(&dir);
    let s = start(&db);
    let id = s.world_id.clone().unwrap();
    let s = db.checkpoint(s.revision, "出会い前".into()).unwrap();
    let slot = db.checkpoints(id).unwrap()[0].id.clone();
    let turn = db.prepare(s.revision, "二人を紹介する".into()).unwrap();
    assert!(turn.request().instructions.contains("人物相関図"));
    let after = db.commit_scene(turn, scene("リゼは門番の弟子になった。",json!({
        "entries":[{"page":"リゼ","category":"人物","heading":"人間関係","body":"→ [[門番]]：師と仰ぐ"}],
        "secrets":[{"topic":"内通","fact":"ルカは門番の密偵","tags":["門番","ルカ"]}]
    }))).unwrap();
    let archive = db.record_at(after.revision.clone(), 1).unwrap();
    assert!(person_relations(archive.before).is_empty());
    assert_eq!(person_relations(archive.after).len(), 1);
    assert_eq!(bonds(&db, &after, 1).len(), 1);
    let mut w = after.world.unwrap();
    w.pages[1].sections.last_mut().unwrap().body = "← [[門番]]：稽古をつける".into();
    let edit = db.save_world(after.revision, w).unwrap();
    let world = edit.world.unwrap();
    assert_eq!(person_relations(world.clone())[0].source, world.pages[2].id);
    let old = db.restore(edit.revision, slot).unwrap();
    assert!(person_relations(old.world.unwrap()).is_empty());
}

#[test]
fn private_beliefs_follow_people_and_only_the_current_path() {
    let dir = tempfile::tempdir().unwrap();
    let db = open(&dir);
    let s = start(&db);
    let id = s.world_id.clone().unwrap();
    let s = db
        .checkpoint(s.revision, "通行証を見せる前".into())
        .unwrap();
    let slot = db.checkpoints(id.clone()).unwrap()[0].id.clone();
    let gate = &s.world.as_ref().unwrap().pages[2].id;
    let turn = db
        .prepare(s.revision.clone(), "通行証を見せる".into())
        .unwrap();
    let reply = scene(
        "門番が通行証を確かめた。リゼと握手した。",
        json!({
            "knowledge":[{"person":gate,"topic":"行先","kind":"疑い","belief":"行先は北かもしれない","source":"通行証","evidence":"門番が通行証を確かめた"}],
            "milestones":[{"person":"リゼ","summary":"握手して和解した","relation":"友人","evidence":"リゼと握手した"}]
        }),
    );
    let after = db.commit_scene(turn, reply).unwrap();
    let db = open(&dir);
    let current = context(&db, &after);
    for word in [
        "行先は北かもしれない",
        "疑い",
        "北の砦に向かう",
        "酒場",
        "本人から聞いた",
    ] {
        assert!(current.contains(word));
    }
    assert!(!current.contains("南の港"));
    let pending = db.prepare(after.revision.clone(), "歩く".into()).unwrap();
    let search = db.lookup(pending, r#"【検索】["南の港"]"#.into()).unwrap();
    assert!(!search.input[0].content.contains("南の港に向かう"));
    assert_eq!(moments(&db, &after, 1, 0).len(), 1);
    assert_eq!(moments(&db, &after, 1, 1)[1].relation, "友人");
    assert_eq!(bonds(&db, &after, 0)[0].relation, "相談相手");
    assert_eq!(bonds(&db, &after, 1).len(), 1);
    assert_eq!(bonds(&db, &after, 1)[0].relation, "友人");
    let after = db
        .checkpoint(after.revision, "通行証を見せた後".into())
        .unwrap();
    let later = db
        .checkpoints(id.clone())
        .unwrap()
        .into_iter()
        .find(|save| save.turns == 1)
        .unwrap()
        .id;
    let redo = db.rewrite(after.revision.clone()).unwrap();
    let request = &redo.request().input[0].content;
    assert!(request.contains("南の港に向かう") && !request.contains("北かもしれない"));
    assert!(db.commit_scene(redo.clone(), "途中".into()).is_err());
    assert_eq!(db.snapshot().unwrap(), after);
    let other = db.commit(redo, "門は閉じていた。".into()).unwrap();
    assert_eq!(moments(&db, &other, 1, 2).len(), 1);
    assert_eq!(bonds(&db, &other, 2)[0].relation, "相談相手");
    assert!(context(&db, &other).contains("南の港に向かう"));
    let copy = db.select_book(other.revision, id.clone(), true).unwrap();
    assert!(moments(&db, &copy, 1, 3).is_empty());
    assert!(bonds(&db, &copy, 3).is_empty());
    let original = db.select_book(copy.revision, id, false).unwrap();
    let recovered = db.restore(original.revision, later).unwrap();
    assert_eq!(moments(&db, &recovered, 1, 5).len(), 2);
    assert!(context(&db, &recovered).contains("行先は北かもしれない"));
    let restored = db.restore(recovered.revision, slot).unwrap();
    assert_eq!(moments(&db, &restored, 1, 5).len(), 1);
    assert_eq!(moments(&db, &restored, 1, 5)[0].relation, "相談相手");
    assert_eq!(bonds(&db, &restored, 5)[0].relation, "相談相手");
    assert!(context(&db, &restored).contains("南の港に向かう"));
    assert!(
        db.shared_moments(after.revision, "x".into(), "y".into(), 1)
            .is_err()
    );
}

#[test]
fn renamed_and_ambiguous_people_never_merge_or_disclose_notes() {
    let dir = tempfile::tempdir().unwrap();
    let db = open(&dir);
    let s = start(&db);
    let mut w = s.world.unwrap();
    w.pages[1].title = "リズ".into();
    w.pages[3].title = "リズ".into();
    let other = w.pages[3].id.clone();
    let edited = db.save_world(s.revision, w).unwrap();
    let pending = db
        .prepare(edited.revision, "（王家の隠し扉）".into())
        .unwrap();
    let s=db.commit_scene(pending,scene("二人目のリズと初めて会う。",json!({
        "secrets":[{"topic":"正体","fact":"王族の末裔","tags":["リズ"]}],
        "knowledge":[
            {"person":"リズ","topic":"行先","kind":"目撃","belief":"混同した記録","source":"旅人","evidence":"初めて会う"},
            {"person":"ルカ","topic":"行先","kind":"伝聞","belief":"存在しない人物","source":"手紙","evidence":"初めて会う"},
            {"person":other,"topic":"扉","kind":"目撃","belief":"内心を盗み見た","source":"主人公","evidence":"王家の隠し扉"}
        ],
        "milestones":[
            {"person":"リズ","summary":"誤った記録","relation":"親友","evidence":"初めて会う"},
            {"person":other,"summary":"王族の末裔","relation":"王家","evidence":"初めて会う"},
            {"person":other,"summary":"初めて知り合う","relation":"知人","evidence":"二人目のリズと初めて会う"},
            {"person":"門番","summary":"噂を聞いた","relation":"信頼度90","evidence":"初めて会う"}
        ]
    }))).unwrap();
    let current = context(&db, &s);
    assert!(current.contains(r#""name":"リズ""#) && current.contains("北の砦に向かう"));
    for wrong in ["混同した記録", "存在しない人物", "内心を盗み見た"] {
        assert!(!current.contains(wrong));
    }
    assert_eq!(moments(&db, &s, 1, 1)[0].turn, 0);
    assert_eq!(moments(&db, &s, 1, 1).len(), 1);
    assert!(moments(&db, &s, 2, 1).is_empty());
    assert_eq!(moments(&db, &s, 3, 1)[0].summary, "初めて知り合う");
    let frame = db.record_at(s.revision.clone(), 0).unwrap();
    let suggestions = db.suggest(s.revision.clone()).unwrap();
    for word in ["北の砦に向かう", "南の港に向かう", "王族の末裔"] {
        assert!(!format!("{frame:?}{s:?}{suggestions:?}").contains(word));
        assert!(
            db.history(s.revision.clone(), 9, word.into())
                .unwrap()
                .is_empty()
        );
    }
}

#[test]
fn old_beliefs_are_ranked_by_person_and_found_by_source() {
    let dir = tempfile::tempdir().unwrap();
    let db = open(&dir);
    let mut s = start(&db);
    for n in 0..22 {
        let turn = db.prepare(s.revision, "出かける".into()).unwrap();
        s=db.commit_scene(turn,scene("ルカが店を見つけた。",json!({"knowledge":[
            {"person":"ルカ","kind":"目撃","topic":format!("店{n}"),"belief":"開店した","source":"店の看板","evidence":"店を見つけた"}
        ]}))).unwrap();
    }
    let turn = db.prepare(s.revision.clone(), "待つ".into()).unwrap();
    assert!(!turn.request().input[0].content.contains("北の砦に向かう"));
    let addressed = db.prepare(s.revision.clone(), "リゼを呼ぶ".into()).unwrap();
    assert!(
        addressed.request().input[0]
            .content
            .contains("北の砦に向かう")
    );
    let lookup = db
        .lookup(turn, r#"【検索】["本人から聞いた"]"#.into())
        .unwrap();
    assert!(lookup.input[0].content.contains("北の砦に向かう"));
    assert_eq!(moments(&db, &s, 1, 22).len(), 1);
}
