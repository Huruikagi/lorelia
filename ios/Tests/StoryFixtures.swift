import XCTest
@testable import Lorelia

enum StoryFixtures {
    static func sample() throws -> World {
        try parseWorld(text: """
        {"title":"王都の夜","player":"ミナ","setting":"王都","situation":"日没","pages":[
          {"title":"ミナ","category":"人物","sections":[{"heading":"来歴","body":"門番だった"}]},
          {"title":"北門","category":"場所","sections":[{"heading":"歴史","body":"建造された"}]}]}
        """)
    }

    static let goblins = "草むらが揺れ、三つの顔がのぞいた。\nゴブリンA「止まれ、ここは俺たちの森だぞ」\nゴブリンB「その袋、何が入ってるんだ？」\nゴブリンC「パンの匂いがする！」\n三匹は揃って鼻を動かした。"

    static func mobScene() -> StoryStream {
        StoryStream(text: """
        \(goblins)
        【記録】
        {"at":"0042-03-31 18:30","summary":"森で出会った。","entries":[],"rules":[],"mobs":{"ゴブリンA":"ゴブリン","ゴブリンB":"ゴブリン","ゴブリンC":"ゴブリン"}}
        """, completed: true)
    }

    static func friendship(_ local: LocalStory) async throws -> StorySnapshot {
        var world = try sample()
        let id = UUID().uuidString
        world.replacePage(WikiPage(id: id, title: "リゼ", category: "人物", shortName: "", avatar: avatarPresets()[5],
                                    photo: nil, sections: [
                                        WikiSection(heading: "基本情報", body: "王都の北門を守る衛兵。", links: []),
                                        WikiSection(heading: "人柄", body: "ぶっきらぼうだが、子どもには甘い。", links: [])
                                    ]))
        let initial = try await local.load()
        var state = try await local.save(initial, world: world)
        let rows = [
            ("", "リゼ「待って。通行証を見せて」", "北門で衛兵のリゼと出会った", "顔見知り"),
            ("旧い通行証を差し出す。", "リゼ「……今回だけよ」\n小さなため息とともに門が開いた。", "期限切れの通行証を見逃してくれた", "恩人"),
            ("一緒に海に行こう。", "リゼ「春になったら、ね」\n彼女は小指を差し出した。", "春になったら一緒に海へ行く約束をした", "友人")
        ]
        for (i, row) in rows.enumerated() {
            let turn = try await local.prepare(state, text: i == 0 ? nil : row.0)
            let fields: [String: Any] = [
                "at": "0042-04-0\(i + 1) 18:30", "summary": "北門", "entries": [], "rules": [],
                "milestones": [["person": id, "summary": row.2, "relation": row.3, "evidence": row.1]],
                "knowledge": [["person": id, "topic": "任務", "kind": "伝聞", "belief": "明日は交代勤務",
                               "source": "隊長の伝言", "evidence": row.1]]
            ]
            let data = try JSONSerialization.data(withJSONObject: fields)
            let raw = row.1 + "\n【記録】\n" + String(decoding: data, as: UTF8.self)
            state = try await local.finish(turn, stream: StoryStream(text: raw, completed: true))
        }
        return state
    }

    static func longStory(_ local: LocalStory, turns: Int) async throws -> StorySnapshot {
        let empty = try await local.load()
        var state = try await local.save(empty, world: sample())
        let actions = ["あたりを見回す", "門の外を指さす", "もう少し待つ", "耳を澄ませる"]
        let lines = ["王都の北門に日が落ちた。", "門番と、次の満月に北門で会う約束を交わした。",
                     "風に乗って、遠くから馬の足音が聞こえる。", "店じまいをした行商人が門のほうへ歩いてくる。"]
        for n in 0...turns {
            let turn = try await local.prepare(state, text: n == 0 ? nil : actions[n % 4])
            let line = n == 1 ? "「満月の夜、鐘が三度鳴ったらここで」" : lines[n % 4]
            let data = """
            \(line)
            【記録】
            {"at":"0042-03-31 18:30","summary":"門の前","recap":"\(lines[n % 4])","entries":[],"rules":[]}
            """
            state = try await local.finish(turn, stream: StoryStream(text: data, completed: true))
        }
        return state
    }

    static func interlude(_ local: LocalStory) async throws -> (StorySnapshot, Interlude) {
        let empty = try await local.load()
        var world = try sample()
        var friend = world.pages[0]
        friend.id = UUID().uuidString
        friend.title = "リゼ"
        friend.avatar = avatarPresets()[2]
        world.replacePage(friend)
        world.timeline.era = "星航暦"
        world.timeline.at = "0042-04-12 09:00"
        let draft = try await local.save(empty, world: world)
        let opening = try await local.prepare(draft)
        let start = try await local.finish(opening, stream: StoryStream(text: """
        リゼは港へ聞き込みに出かけた。
        【記録】
        {"at":"0042-04-12 09:00","summary":"宿","entries":[],"rules":[],
         "away":[{"person":"リゼ","goal":"船員を探す","place":"港","progress":"隠し通路を発見した"}]}
        """, completed: true))
        let turn = try await local.prepare(start, text: "宿でリゼを待つ。")
        let state = try await local.finish(turn, stream: StoryStream(text: """
        西日が差し込むころ、リゼが宿に帰ってきた。
        リゼ「港であの船員を見つけたよ。明日の朝、船を出すって」
        【記録】
        {"at":"0042-04-12 16:30","summary":"リゼと合流","entries":[],"rules":[],"returned":["リゼ"],
         "interludes":[{"person":"リゼ","evidence":"リゼ「港であの船員を見つけたよ。明日の朝、船を出すって」"}]}
        """, completed: true))
        let items = try await local.interludes(state.revision, first: 1, through: 1)
        return (state, try XCTUnwrap(items.first))
    }

    static func calendar(_ local: LocalStory) async throws -> StorySnapshot {
        let empty = try await local.load()
        var world = try sample()
        world.timeline.era = "星航暦"
        world.timeline.at = "0042-04-10 09:30"
        let draft = try await local.save(empty, world: world)
        let start = try await local.prepare(draft)
        let scene = """
        門番に、十七日の夜に会おうと誘われた。
        【記録】
        {"at":"0042-04-10 09:30","summary":"北門","entries":[],
         "rules":[{"topic":"北門","previous":"夜間閉鎖","next":"終日開放","decided":"0042-04-10 09:30","starts":"0042-04-21 06:00"}],
         "events":[{"at":"0042-04-17 19:00","what":"北門で門番と会う","known":true},{"at":"0042-04-12 19:30","what":"宿で夕食","known":true},{"at":"0042-04-13 23:00","what":"内通者の密会"}]}
        """
        let first = try await local.finish(start, stream: StoryStream(text: scene, completed: true))
        let turn = try await local.prepare(first, text: "宿へ戻る。")
        let next = try await local.finish(turn, stream: StoryStream(text: """
        宿に戻ると、一通の手紙が届いていた。
        【記録】
        {"at":"0042-04-12 16:20","summary":"宿で手紙を受け取る","entries":[],"rules":[]}
        """, completed: true))
        let step = JournalStep(thread: "letter", turn: 1, kind: .promise, title: "手紙の返事を出す",
                               partner: "門番", deadline: "星航暦42年4月15日", note: "", status: .open)
        return try await local.saveJournal(next, journal: StoryJournal(pins: [], steps: [step]))
    }

    static func journal(_ local: LocalStory) async throws -> StorySnapshot {
        let story = try await longStory(local, turns: 3)
        let choices = try await local.pinChoices(story, turn: 1)
        let pin = try XCTUnwrap(choices.last)
        let promise = JournalStep(thread: "gate", turn: 1, kind: .promise, title: "北門で落ち合う",
                                  partner: "門番", deadline: "次の満月", note: "鐘が三度鳴ったら", status: .open)
        return try await local.saveJournal(story, journal: StoryJournal(pins: [pin], steps: [promise]))
    }
}
