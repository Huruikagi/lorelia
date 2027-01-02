import XCTest
import SwiftUI
import UIKit
@testable import Lorelia

final class WikiTests: XCTestCase {
    private func sample() throws -> World {
        try parseWorld(text: """
        {"title":"王都の夜","player":"ミナ","setting":"王都","situation":"日没","pages":[
          {"title":"ミナ","category":"人物","sections":[{"heading":"来歴","body":"門番だった"}]},
          {"title":"北門","category":"場所","sections":[{"heading":"歴史","body":"建造された"}]}]}
        """)
    }

    func testPortraitsRespectSpeakersAndKeepTermLinks() throws {
        var world = try sample()
        let presets = avatarPresets()
        world.pages[0].avatar = presets[0]
        var guest = world.pages[0]
        guest.id = UUID().uuidString
        guest.title = "ルカ"
        guest.avatar = presets[1]
        world.replacePage(guest)
        let cast = SceneCast(world)
        let prose = "北門の鐘が鳴った。\nミナ「ルカ、聞こえた？」\nルカ：「うん」\n風がやんだ。\n「誰だ」"
        let blocks = cast.blocks(TranscriptLinks.annotate(prose, pages: world.pages, turn: 1))
        XCTAssertEqual(blocks.map { String($0.text.characters) }.joined(separator: "\n"), prose)
        XCTAssertEqual(blocks.map(\.portrait), [nil, presets[0], presets[1], nil])
        XCTAssertEqual(blocks[1].text.runs.compactMap { $0.link?.path }, ["/1/" + world.player, "/1/" + guest.id])
        XCTAssertNil(cast.speaker("ミナ「行こう」と言った。"))
        XCTAssertNil(cast.speaker("ルカ「はい」ミナ「えっ」"))
        XCTAssertNil(cast.speaker("北門「風」"))
        guest.id = UUID().uuidString
        world.replacePage(guest)
        XCTAssertNil(SceneCast(world).speaker("ルカ「どっち？」"))
        XCTAssertEqual(cast.speaker("ルカ「僕だ」"), presets[1])
    }

    func testSharedCaptionsNeverIdentifySpeakers() throws {
        var world = try sample()
        world.pages[0].shortName = "ミー"
        var guest = world.pages[0]
        guest.id = "mia"
        guest.title = "ミア"
        world.replacePage(guest)
        let cast = SceneCast(world, turn: 2)
        XCTAssertEqual(cast.shortNames, ["ミナ": "ミー", "ミア": "ミー"])
        XCTAssertNil(cast.speaker("ミー「どっち？」"))
        let lines = "ミナ：「ミア！」\nミア「ミナ、こっち"
        let blocks = cast.blocks(AttributedString(lines), hideNames: true, streaming: true)
        XCTAssertEqual(blocks.compactMap { $0.speakerLink?.lastPathComponent }, [world.player, guest.id])
        XCTAssertEqual(blocks.map { String($0.text.characters) }, ["「ミア！」", "「ミナ、こっち"])
        var later = world
        later.pages[0].title = "別人"
        later.pages[0].shortName = "秘密"
        XCTAssertEqual(SceneCast(world, roster: later).playerShortName, "ミー")
    }

    func testPortraitLinksAreIndependentOfNameVisibilityAndTextLinks() throws {
        var world = try sample()
        let raw = "  ミナ ： 「北門へ急いで、ミナ！」\nミナ:「走って」\nミナが走る。\n旅人「誰？」"
        let links = TranscriptLinks.annotate(raw, pages: world.pages, turn: 7)
        let cast = SceneCast(world, turn: 7)
        let path = "/7/" + world.player
        XCTAssertEqual(cast.playerLink?.path, path)
        for style in TermStyle.allCases {
            let styled = style.apply(to: links)
            let blocks = cast.blocks(styled, hideNames: true)
            XCTAssertEqual(blocks.count, 3)
            guard blocks.count == 3 else { return }
            XCTAssertEqual(blocks[0].speakerName, "ミナ")
            XCTAssertEqual(String(blocks[0].text.characters), "「北門へ急いで、ミナ！」")
            XCTAssertEqual(String(blocks[1].text.characters), "「走って」")
            XCTAssertEqual(blocks[1].speakerLink?.path, path)
            XCTAssertEqual(String(blocks[2].text.characters), "ミナが走る。\n旅人「誰？」")
            XCTAssertEqual(blocks[0].speakerLink?.path, path)
            XCTAssertEqual(cast.blocks(styled).compactMap { $0.speakerLink?.path }, [path, path])
            let inside = blocks[0].text.runs.compactMap { $0.link?.path }
            XCTAssertEqual(inside, style == .off ? [] : ["/7/" + world.pages[1].id])
            XCTAssertEqual(styled.runs.contains { $0.underlineStyle != nil }, style == .standard)
        }
        let prose = TranscriptLinks.annotate("ミナが笑う。\nミナ「北門へ」", pages: world.pages, turn: 7)
        XCTAssertEqual(cast.blocks(prose, hideNames: true).last?.speakerLink?.path, path)
        XCTAssertEqual(String(links.characters), raw)
        XCTAssertEqual(cast.blocks(links).map { String($0.text.characters) }.joined(separator: "\n"), raw)
        var twin = world.pages[0]
        twin.id = UUID().uuidString
        world.replacePage(twin)
        let ambiguous = SceneCast(world, turn: 7).blocks(links, hideNames: true)
        XCTAssertEqual(ambiguous.count, 1)
        XCTAssertNil(ambiguous.first?.speakerLink)
        XCTAssertEqual(ambiguous.first?.text, links)
    }

    func testStreamingDialogueRecognizesOnlyTheOpenTailWithoutEditingIt() throws {
        var world = try sample()
        world.pages[0].photo = "custom-photo"
        world.mobs = [MobPortrait(name: "門番", parts: try XCTUnwrap(mobStyles().first).parts)]
        let cast = SceneCast(world)
        for suffix in ["「", "：「ま", " : 「待って", "「待って」"] {
            let text = AttributedString("霧の中。\nミナ" + suffix)
            let blocks = cast.blocks(text, hideNames: true, streaming: true)
            XCTAssertEqual(blocks.count, 2)
            let last = try XCTUnwrap(blocks.last)
            XCTAssertEqual(last.portrait, world.pages[0].portraitParts)
            XCTAssertEqual(last.photo, "custom-photo")
            XCTAssertNil(last.speakerLink)
            XCTAssertEqual(String(last.text.characters), String(suffix.drop(while: { $0 != "「" })))
            XCTAssertEqual(String(cast.blocks(text, streaming: true).last!.text.characters), "ミナ" + suffix)
        }
        let text = AttributedString("ミナ「はい」\n門番「待て")
        XCTAssertEqual(cast.blocks(text, streaming: true).last?.mob, world.mobs.first)
        XCTAssertNil(cast.blocks(text).last?.mob)
        XCTAssertEqual(cast.blocks(AttributedString("ミナ「はい」\n門番「待て」")).last?.mob, world.mobs.first)
        for raw in ["ミナ", "ミナが「", "「誰", "旅人「", "ミナ「はい」と答える", "ミナ「未完\n地の文", "ミナ「「"] {
            let blocks = cast.blocks(AttributedString(raw), hideNames: true, streaming: true)
            XCTAssertTrue(blocks.allSatisfy { $0.portrait == nil }, raw)
            XCTAssertEqual(blocks.first?.text, AttributedString(raw))
        }
        var twin = world.pages[0]
        twin.id = UUID().uuidString
        world.pages.append(twin)
        XCTAssertNil(SceneCast(world).blocks(AttributedString("ミナ「"), streaming: true).first?.portrait)
    }

    func testStreamingCastFollowsRewriteAndRollingHistory() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let local = LocalStory(subject: "stream", root: root)
        let prior = try await longStory(local, turns: 20)
        let old = try await local.termLinks(prior)
        let turn = try await local.prepare(prior, text: "草むらを覗く")
        let saved = try await local.finish(turn, stream: mobScene())
        let current = old.committing(saved, after: prior)
        let loaded = try await local.termLinks(saved)
        XCTAssertEqual(current.casts.count, loaded.casts.count)
        XCTAssertNil(current.casts[-1])
        for (i, cast) in loaded.casts {
            XCTAssertEqual(current.casts[i]?.playerLink, cast.playerLink)
            XCTAssertEqual(current.casts[i]?.mobs, Optional(cast.mobs))
        }
        XCTAssertNotNil(current.casts[39]?.mobs["ゴブリンA"])
        let retry = try await local.prepare(saved, rewrite: true)
        let before = SceneCast(retry.startingWorld())
        XCTAssertNil(before.speaker("ゴブリンA「またな」"))
        let corrected = try await local.finish(retry, stream: StoryStream(text: """
        ミナ「ここには誰もいない」
        【記録】
        {"at":"0042-03-31 18:31","summary":"草むら","entries":[],"rules":[]}
        """, completed: true))
        let replaced = current.committing(corrected, after: saved)
        XCTAssertNil(replaced.casts[39]?.mobs["ゴブリンA"])
        XCTAssertEqual(replaced.casts[39]?.speaker("ミナ「はい」"), before.player)
        XCTAssertEqual(replaced.casts[37]?.playerLink, current.casts[37]?.playerLink)
    }

    @MainActor func testTappablePortraitsKeepTheSameRowSize() async throws {
        let suite = "portrait-layout-" + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let world = try sample()
        let cast = SceneCast(world)
        let line = "ミナ「はい」"
        let linked = TranscriptLinks.annotate(line, pages: world.pages, turn: 1)
        let linkedCast = SceneCast(world, turn: 1)
        XCTAssertNotNil(linkedCast.blocks(linked, hideNames: true).first?.speakerLink)
        var editable = cast
        editable.mobs["ミナ"] = MobPortrait(name: "ミナ", parts: avatarPresets()[0])

        for size in PortraitSize.allCases {
            defaults.set(size.rawValue, forKey: DisplayKey.portraitSize)
            func rowSize(_ text: AttributedString, _ speakers: SceneCast) -> CGSize {
                let row = Dialogue(text: text, cast: speakers, editMob: { _ in })
                    .fixedSize().defaultAppStorage(defaults)
                return UIHostingController(rootView: row)
                    .sizeThatFits(in: CGSize(width: 335, height: 667))
            }
            defaults.removeObject(forKey: DisplayKey.speakerPosition)
            defaults.removeObject(forKey: DisplayKey.speakerNames)
            let initial = rowSize(AttributedString(line), cast)
            for position in SpeakerPosition.allCases {
                defaults.set(position.rawValue, forKey: DisplayKey.speakerPosition)
                let plain = rowSize(AttributedString(line), cast)
                XCTAssertGreaterThanOrEqual(plain.height, size.points)
                XCTAssertEqual(rowSize(linked, linkedCast), plain, size.rawValue)
                XCTAssertEqual(rowSize(AttributedString(line), editable), plain, size.rawValue)
                if position == .below {
                    XCTAssertEqual(initial, plain)
                    var long = linkedCast
                    long.shortNames["ミナ"] = "エリザベート・フォン・ローゼン"
                    XCTAssertEqual(rowSize(linked, long), plain)
                } else if position == .hidden {
                    XCTAssertLessThan(plain.height, initial.height)
                }
            }
            for legacy in [true, false] {
                defaults.removeObject(forKey: DisplayKey.speakerPosition)
                defaults.set(legacy, forKey: DisplayKey.speakerNames)
                let old = rowSize(linked, linkedCast)
                let expected: SpeakerPosition = legacy ? .inline : .hidden
                defaults.set(expected.rawValue, forKey: DisplayKey.speakerPosition)
                XCTAssertEqual(rowSize(linked, linkedCast), old)
                defaults.set(SpeakerPosition.below.rawValue, forKey: DisplayKey.speakerPosition)
                XCTAssertEqual(rowSize(linked, linkedCast), initial)
            }
        }
    }

    func testPortraitEditsAndArchivedCastSurviveReopening() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let db = LocalStory(subject: "portraits", root: root)
        let initial = try await longStory(db, turns: 0)
        var world = try XCTUnwrap(initial.world)
        let old = world.pages[0].portraitParts
        world.pages[0].shortName = "みーちゃん"
        world.pages[0].avatar = old
        world.pages[0].avatar[6] = (old[6] + 1) % 10
        let cheeks = try XCTUnwrap(avatarSlots().firstIndex { $0.name == "頬" })
        XCTAssertEqual(avatarSlots()[cheeks].labels, ["なし", "うっすら", "しっかり"])
        world.pages[0].avatar[cheeks] = (old[cheeks] + 1) % 3
        _ = try await db.save(initial, world: world)
        let reopened = LocalStory(subject: "portraits", root: root)
        let state = try await reopened.load()
        XCTAssertEqual(state.world?.pages[0].avatar, world.pages[0].avatar)
        let links = try await reopened.termLinks(state, terms: false)
        XCTAssertTrue(links.lines.isEmpty)
        XCTAssertEqual(links.casts[-1]?.player, old)
        let history = try await reopened.sceneCast(state, turn: 0)
        XCTAssertEqual(history.speakerLinks["ミナ"]?.path, "/0/" + world.player)
        XCTAssertEqual(history.playerLink, links.casts[-1]?.playerLink)
        XCTAssertEqual(links.casts[-1]?.playerShortName, "みーちゃん")
        XCTAssertEqual(history.shortNames["ミナ"], "みーちゃん")
        world.pages[0].shortName = ""
        let cleared = try await reopened.save(state, world: world)
        let refreshed = try await reopened.sceneCast(cleared, turn: 0)
        XCTAssertNil(refreshed.shortNames["ミナ"])
        let data = try XCTUnwrap(avatarPng(parts: old, size: 120))
        XCTAssertEqual(UIImage(data: data)?.size.width, 120)
    }

    private let goblins = "草むらが揺れ、三つの顔がのぞいた。\nゴブリンA「止まれ、ここは俺たちの森だぞ」\nゴブリンB「その袋、何が入ってるんだ？」\nゴブリンC「パンの匂いがする！」\n三匹は揃って鼻を動かした。"

    private func mobScene() -> StoryStream {
        StoryStream(text: """
        \(goblins)
        【記録】
        {"at":"0042-03-31 18:30","summary":"森で出会った。","entries":[],"rules":[],"mobs":{"ゴブリンA":"ゴブリン","ゴブリンB":"ゴブリン","ゴブリンC":"ゴブリン"}}
        """, completed: true)
    }

    func testMobRosterAndPreviousSceneColors() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let db = LocalStory(subject: "mob", root: root)
        let empty = try await db.load()
        let draft = try await db.save(empty, world: sample())
        let pending = try await db.prepare(draft)
        let first = try await db.finish(pending, stream: mobScene())
        var world = try XCTUnwrap(first.world)
        XCTAssertEqual(world.pages.count, 2)
        XCTAssertEqual(Set(world.mobs.map(\.parts)).count, 3)
        let originalB = world.mobs[1]
        var a = world.mobs[0]
        a.parts[1] = 3
        world.setMob(a)
        XCTAssertEqual(world.mobs[1], originalB)
        let edited = try await db.save(first, world: world)
        let turn = try await db.prepare(edited, text: "袋を開く")
        let second = try await db.finish(turn, stream: mobScene())
        var latest = try XCTUnwrap(second.world)
        latest.mobs[0].parts[1] = 4
        _ = try await db.save(second, world: latest)
        let reopened = LocalStory(subject: "mob", root: root)
        let state = try await reopened.load()
        let links = try await reopened.termLinks(state, terms: false)
        let history = try await reopened.sceneCast(state, turn: 0)
        XCTAssertEqual(links.casts[-1]?.mobs[a.name], a)
        XCTAssertEqual(history.mobs[a.name], a)
        XCTAssertEqual(links.casts[1]?.mobs[a.name], latest.mobs[0])
        let blocks = history.blocks(AttributedString(goblins))
        XCTAssertEqual(blocks.compactMap(\.mob), world.mobs)
        XCTAssertEqual(blocks.count, 5)
        XCTAssertTrue(blocks.allSatisfy { $0.speakerLink == nil })
        var person = latest.pages[0]
        person.title = a.name
        latest.replacePage(person)
        XCTAssertNil(SceneCast(latest).mobs[a.name])
        XCTAssertEqual(SceneCast(latest).speaker("ゴブリンA「どうも」"), person.portraitParts)
    }

    func testLinkEditingAndReverseLookup() throws {
        var world = try sample()
        var hero = world.pages[0]
        var gate = world.pages[1]
        hero.sections[0].body = "北門に立つ\n- 当番"
        hero.sections[0].connect(label: "北門", to: gate)
        world.replacePage(hero)
        XCTAssertEqual(world.referring(to: gate.id).map(\.id), [hero.id])
        gate.title = "旧北門"
        world.replacePage(gate)
        XCTAssertEqual(world.referring(to: gate.id).first?.title, "ミナ")
        hero.sections[0].unlink("北門")
        world.replacePage(hero)
        XCTAssertTrue(world.referring(to: gate.id).isEmpty)
        XCTAssertEqual(hero.sections[0].body, "北門に立つ\n- 当番")
        XCTAssertTrue(world.complete)
        XCTAssertEqual(world.people.count, 1)
        XCTAssertTrue(wikiTemplates().contains { $0.category == "国家" })
    }

    func testLinkingTwoNamesInOneSentence() throws {
        let world = try sample()
        var section = WikiSection(heading: "記録", body: "ミナは北門の門番だった。", links: [])
        for page in world.pages { section.connect(label: page.title, to: page) }
        XCTAssertEqual(section.body, "[[ミナ]]は[[北門]]の門番だった。")
    }

    func testAutomaticRecordSurvivesReloadAndRewindsForRetry() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let db = LocalStory(subject: "clock", root: root)
        let initial = try await db.load()
        let draft = try await db.save(initial, world: sample())
        let opening = try await db.prepare(draft)
        let reply = """
        明日から通れる。
        【記録】
        {"at":"0042-03-31 18:30","summary":"夕暮れ","entries":[
        {"page":"ミナ","category":"人物","heading":"近況","body":"門前で待っている"}],
        "rules":[{"topic":"北門","previous":"日没で閉門","next":"常時開放","decided":"0042-03-31 18:00","starts":"0042-04-01 00:00"}]}
        """
        _ = try await db.finish(opening, stream: StoryStream(text: reply, completed: true))
        let reopened = LocalStory(subject: "clock", root: root)
        let story = try await reopened.load()
        XCTAssertEqual(story.opening, "明日から通れる。")
        let record = try await reopened.archive(story, turn: 0)
        XCTAssertEqual(record.changedPages.map(\.title), ["ミナ"])
        XCTAssertEqual(record.newRules.first?.next, "常時開放")
        XCTAssertEqual(activeRules(timeline: record.after.timeline).first?.text, "日没で閉門")
        let retry = try await reopened.prepare(story, rewrite: true)
        XCTAssertFalse(retry.request().input[0].content.contains("門前で待っている"))
        do {
            _ = try await reopened.finish(retry, stream: StoryStream(text: "本文のみ", completed: true))
            XCTFail("Missing metadata must not overwrite the previous scene")
        } catch StoryError.InvalidRecord {}
        let unchanged = try await reopened.load()
        XCTAssertEqual(unchanged.revision, story.revision)
    }

    private func friendship(_ local: LocalStory) async throws -> StorySnapshot {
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

    func testSharedHistoryFollowsTheArchiveCutoff() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let local = LocalStory(subject: "walk", root: root)
        let state = try await friendship(local)
        let world = try XCTUnwrap(state.world)
        let id = try XCTUnwrap(world.pages.last?.id)
        let reopened = LocalStory(subject: "walk", root: root)
        XCTAssertNil(SharedHistory(local: reopened, story: state, turn: 0, before: true))
        let before = try XCTUnwrap(SharedHistory(local: reopened, story: state, turn: 2, before: true))
        let past = try await before.load(player: world.player, person: id)
        XCTAssertEqual(past.map(\.relation), ["顔見知り", "恩人"])
        let current = try XCTUnwrap(SharedHistory(local: reopened, story: state))
        let all = try await current.load(player: world.player, person: id)
        XCTAssertEqual(all.map(\.turn), [0, 1, 2])
        XCTAssertEqual(all.last?.relation, "友人")
        let meeting = try XCTUnwrap(all.first { $0.turn == 1 })
        let scene = try await reopened.history(state, through: meeting.turn)
        XCTAssertEqual(scene.first?.prompt, "旧い通行証を差し出す。")
        XCTAssertTrue(scene.first?.reply.contains("今回だけよ") == true)
        let next = try await reopened.prepare(state, text: "リゼに聞く")
        XCTAssertTrue(next.request().input[0].content.contains("明日は交代勤務"))
        let suggestions = try await reopened.suggestions(state)
        XCTAssertFalse(suggestions.input[0].content.contains("明日は交代勤務"))
    }

    private func longStory(_ local: LocalStory, turns: Int) async throws -> StorySnapshot {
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

    private func interludeFixture(_ local: LocalStory) async throws -> (StorySnapshot, Interlude) {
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

    func testInterludeIsOptionalAndOnlyCompletedTextIsCached() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let local = LocalStory(subject: "side", root: root)
        let (state, item) = try await interludeFixture(local)
        let plan = try await local.planReading(state.revision, item)
        XCTAssertTrue(plan.input[0].content.contains("船員"))
        XCTAssertFalse(plan.input[0].content.contains("隠し通路"))
        XCTAssertTrue(item.period(era: "星航暦").contains("09:00 〜 16:30"))
        let before = try await local.interludes(state.revision, first: 0, through: 0, person: item.person)
        XCTAssertTrue(before.isEmpty)
        do {
            _ = try await local.finishReading(state.revision, item, stream: StoryStream(text: "途中"))
            XCTFail("Saved partial interlude")
        } catch is Failure {}
        let partial = try await local.reading(state.revision, item)
        XCTAssertNil(partial)
        let story = "船員を見つけたとき、リゼは息を切らしていた。"
        _ = try await local.finishReading(state.revision, item, stream: StoryStream(text: story, completed: true))
        let reopened = LocalStory(subject: "side", root: root)
        let saved = try await reopened.reading(state.revision, item)
        XCTAssertEqual(saved, story)
        let same = try await reopened.load()
        XCTAssertEqual(same.revision, state.revision)
        XCTAssertEqual(same.turnCount, state.turnCount)
        XCTAssertEqual(same.world?.timeline.at, state.world?.timeline.at)
    }

    private func calendarFixture(_ local: LocalStory) async throws -> StorySnapshot {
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

    func testCalendarNavigationAndAdvanceKeepTheStoryUntouched() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let local = LocalStory(subject: "calendar", root: root)
        let state = try await calendarFixture(local)
        let clock = try XCTUnwrap(state.world?.timeline)
        let day = CalendarCursor(at: clock.at)
        XCTAssertEqual(day.date, "0042-04-12")
        XCTAssertEqual(day.shifted(-4)?.date, "0041-12-01")
        XCTAssertEqual(day.shifted(9)?.date, "0043-01-01")
        XCTAssertNil(CalendarCursor(at: "0001-01-01").shifted(-1))
        XCTAssertNil(CalendarCursor(at: "9999-12-31").shifted(1))
        let data = try await local.calendar(revision: state.revision, year: day.year, month: day.month)
        XCTAssertEqual(data.days, 30)
        XCTAssertEqual(data.entries.map(\.kind), [.scene, .scene, .scheduled, .deadline, .scheduled, .rule])
        XCTAssertEqual(data.entries.compactMap(\.turn), [0, 1])
        let dinner = AdvanceDraft(clock: clock, draft: "", target: data.entries[2].at)
        XCTAssertEqual(timeCommand(at: clock.at, text: dinner.text)?.target, "0042-04-12 19:30")
        XCTAssertEqual(data.entries[3].thread, "letter")
        XCTAssertFalse(data.entries.contains { $0.at.hasPrefix("0042-04-13") })
        let plan = AdvanceDraft(clock: clock, draft: "【3日間】港で待つ", target: "0042-04-17 07:00")
        XCTAssertEqual(plan.mode, .date)
        XCTAssertEqual(plan.activity, "港で待つ")
        XCTAssertEqual(timeCommand(at: clock.at, text: plan.text)?.target, "0042-04-17 07:00")
        let unchanged = try await local.load()
        XCTAssertEqual(unchanged.revision, state.revision)
        XCTAssertEqual(unchanged.world?.timeline, clock)
    }

    @MainActor func testAdvanceDraftAndWaitingUseOneTurnAndRecoverAfterCancellation() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let local = LocalStory(subject: "skip", root: root)
        let story = try await longStory(local, turns: 1)
        let clock = try XCTUnwrap(story.world?.timeline)
        let book = Book()
        book.display(story)
        var plan = AdvanceDraft(clock: clock, draft: "宿で日記をつける")
        book.draft = plan.text
        XCTAssertEqual(book.advance?.target, "0042-04-01 07:00")
        plan.mode = .duration
        book.draft = plan.text
        XCTAssertEqual(book.advance?.target, "0042-04-03 18:30")
        XCTAssertEqual(book.advance?.activity, "宿で日記をつける")
        plan.mode = .date
        plan.month = "4"
        plan.day = "31"
        book.draft = plan.text
        XCTAssertFalse(book.validTurn)
        plan.day = "2"
        book.draft = plan.text
        XCTAssertTrue(book.validTurn)
        XCTAssertEqual(book.advance?.target, "0042-04-02 07:00")
        plan.mode = .event
        plan.event = "仲間が帰るまで"
        book.draft = plan.text
        XCTAssertEqual(book.draft, "【仲間が帰るまで】宿で日記をつける")
        XCTAssertEqual(AdvanceDraft(clock: clock, draft: plan.text).text, plan.text)
        XCTAssertTrue(book.validTurn)
        XCTAssertNil(book.advance?.target)
        book.beginInput(.turn)
        XCTAssertEqual(book.outgoing, plan.text)
        book.endInput(committed: false)
        XCTAssertEqual(book.draft, plan.text)
        let pending = try await local.prepare(story, text: book.draft)
        let data = """
        日が暮れた頃、仲間の足音がした。
        【記録】
        {"at":"0042-03-31 19:30","summary":"宿","entries":[],"rules":[],"pause":"仲間の足音がした"}
        """
        let saved = try await local.finish(pending, stream: StoryStream(text: data, completed: true))
        XCTAssertEqual(saved.turnCount, story.turnCount + 1)
        XCTAssertEqual(saved.world?.timeline.at, "0042-03-31 19:30")
        let redo = try await local.prepare(saved, rewrite: true)
        XCTAssertEqual(redo.request().input.last?.content, plan.text)
        XCTAssertEqual(redo.startingWorld().timeline.at, clock.at)
    }

    func testScheduledArrivalKeepsDraftAndTimeOnFailure() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let local = LocalStory(subject: "arrival", root: root)
        let empty = try await local.load()
        var world = try sample()
        var friend = world.pages[0]
        friend.id = UUID().uuidString
        friend.title = "ルカ"
        world.replacePage(friend)
        let initial = try await local.save(empty, world: world)
        let opening = try await local.prepare(initial)
        let text = """
        ルカは出かけた。
        【記録】
        {"at":"0042-03-31 10:00","summary":"北門","entries":[],"rules":[],
         "events":[{"what":"伝令が到着する","at":"0042-03-31 18:00","who":["ルカ"]}],
         "away":[{"person":"ルカ","place":"港","goal":"荷物の調査","progress":"商人を発見した"}]}
        """
        XCTAssertEqual(visibleScene(text: text), "ルカは出かけた。")
        let state = try await local.finish(opening, stream: StoryStream(text: text, completed: true))
        let suggestions = try await local.suggestions(state)
        let turn = try await local.prepare(state, text: "明日まで待つ")
        for phrase in ["伝令が到着する", "商人を発見した"] {
            XCTAssertTrue(turn.request().input[0].content.contains(phrase))
            XCTAssertFalse(suggestions.input[0].content.contains(phrase))
        }
        let missed = """
        翌朝になった。
        【記録】
        {"at":"0042-04-01 07:00","summary":"北門","entries":[],"rules":[]}
        """
        do {
            _ = try await local.finish(turn, stream: StoryStream(text: missed, completed: true))
            XCTFail("Skipped an appointment")
        } catch StoryError.TimelineMismatch {}
        let unchanged = try await local.load()
        XCTAssertEqual(unchanged.revision, state.revision)
        let fixed = """
        ルカと伝令が来た。
        【記録】
        {"at":"0042-03-31 18:00","summary":"北門","entries":[],"rules":[],
         "happened":[{"id":1,"evidence":"伝令が来た","stop":true}],"returned":["ルカ"]}
        """
        let end = try await local.finish(turn, stream: StoryStream(text: fixed, completed: true))
        XCTAssertEqual(end.turnCount, 1)
        XCTAssertEqual(end.world?.timeline.at, "0042-03-31 18:00")
        let next = try await local.prepare(end, text: "話を聞く")
        XCTAssertFalse(next.request().input[0].content.contains("伝令が到着する"))
        let rewrite = try await local.prepare(end, rewrite: true)
        XCTAssertTrue(rewrite.request().input[0].content.contains("商人を発見した"))
    }

    func testTermLinksRespectOverlapsAmbiguityAndOriginalText() throws {
        let world = try sample()
        var guardPage = world.pages[1]
        guardPage.id = UUID().uuidString
        guardPage.title = "北門警備隊"
        let text = "🌙北門警備隊と北門警備隊。北門とミナ、北門。"
        let linked = TranscriptLinks.annotate(text, pages: world.pages + [guardPage, world.pages[0]], turn: 4)
        XCTAssertEqual(String(linked.characters), text)
        XCTAssertEqual(linked.runs.compactMap { $0.link?.path }, ["/4/" + guardPage.id, "/4/" + world.pages[1].id])
    }

    func testOpeningUsesArchivedNamesAndRecap() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let local = LocalStory(subject: "archive", root: root)
        let state = try await longStory(local, turns: 0)
        var renamed = try XCTUnwrap(state.world)
        renamed.pages[1].title = "旧門"
        let edited = try await local.save(state, world: renamed)
        let links = try await local.termLinks(edited)
        var feed = HistoryFeed()
        feed.receive(try await local.history(edited, through: 0), search: "", through: nil)
        XCTAssertEqual(feed.scenes.map(\.turn), [0])
        XCTAssertNil(feed.more)
        XCTAssertEqual(links.lines[-1]?.runs.compactMap { $0.link?.path }, ["/0/" + renamed.pages[1].id])
    }

    func testSearchAndContinueLongStory() async throws {
        XCTAssertEqual(turnLabel(0), "冒頭")
        XCTAssertEqual(turnLabel(1), "ターン1")
        XCTAssertEqual(turnLabel(10001), "ターン10001")
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let local = LocalStory(subject: "long", root: root)
        let state = try await longStory(local, turns: 35)
        XCTAssertEqual(state.turnCount, 35)
        XCTAssertEqual(state.messages.count, 40)
        var feed = HistoryFeed()
        feed.receive(try await local.history(state, through: 35), search: "", through: nil)
        XCTAssertEqual(feed.scenes.map(\.turn), [31, 32, 33, 34, 35])
        feed.anchor = 31
        XCTAssertEqual(feed.more, 30)
        let earlier = try await local.history(state, through: 30)
        feed.receive(earlier, search: "", through: 30)
        feed.receive(earlier, search: "", through: 30)
        XCTAssertEqual(feed.more, 0)
        XCTAssertEqual(feed.boundary, 31)
        feed.receive(try await local.history(state, through: 0), search: "", through: 0)
        XCTAssertEqual(feed.scenes.map(\.turn), Array(UInt32(0)...35))
        XCTAssertEqual(feed.anchor, 31)
        XCTAssertEqual(feed.boundary, 1)
        XCTAssertNil(feed.more)
        feed.query = "。"
        feed.receive(try await local.history(state, through: 35, query: "。"), search: "。", through: nil)
        XCTAssertNil(feed.boundary)
        let cursor = try XCTUnwrap(feed.more)
        feed.receive(try await local.history(state, through: cursor, query: "。"), search: "。", through: cursor)
        XCTAssertEqual(feed.scenes.map(\.turn), Array((UInt32(0)...35).reversed()))
        XCTAssertNil(feed.more)
        for term in ["門の外", "会う約束", "鐘が三度"] {
            feed.query = term
            feed.receive(try await local.history(state, through: 35, query: term), search: term, through: nil)
            XCTAssertTrue(feed.scenes.contains { $0.turn == 1 })
            XCTAssertNil(feed.anchor)
        }
        feed.receive(earlier, search: "", through: nil)
        XCTAssertEqual(feed.scenes.map(\.turn), [1])
        let linked = try await local.termLinks(state)
        XCTAssertNil(linked.lines[-1])
        XCTAssertEqual(linked.lines[1]?.runs.compactMap { $0.link?.pathComponents[1] }, ["16"])
        let results = try await local.history(state, through: state.turnCount, query: "鐘が三度")
        XCTAssertEqual(results.map(\.turn), [1])
        let next = try await local.prepare(state, text: "合図を思い出す")
        XCTAssertFalse(next.request().input[0].content.contains("鐘が三度"))
        let request = try await local.lookup(next, response: "【検索】[\"鐘\"]")
        XCTAssertTrue(request.input[0].content.contains("鐘が三度"))
        XCTAssertEqual(request.input.last?.content, "合図を思い出す")
        let check = try await local.load()
        XCTAssertEqual(state.revision, check.revision)
    }

    private func journalFixture(_ local: LocalStory) async throws -> StorySnapshot {
        let story = try await longStory(local, turns: 3)
        let choices = try await local.pinChoices(story, turn: 1)
        let pin = try XCTUnwrap(choices.last)
        let promise = JournalStep(thread: "gate", turn: 1, kind: .promise, title: "北門で落ち合う",
                                  partner: "門番", deadline: "次の満月", note: "鐘が三度鳴ったら", status: .open)
        return try await local.saveJournal(story, journal: StoryJournal(pins: [pin], steps: [promise]))
    }

    func testJournalKeepsSceneAndPrivateNotesSeparate() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let local = LocalStory(subject: "journal", root: root)
        let state = try await journalFixture(local)
        var journal = try await local.journal(state)
        let pin = try XCTUnwrap(journal.pins.first)
        XCTAssertTrue(journal.contains(pin))
        XCTAssertTrue(pin.excerpt.contains("満月の夜"))
        var update = try XCTUnwrap(journal.latest.first)
        update.turn = 3
        update.note = "こっそり書いたメモ"
        update.status = .resolved
        journal.steps.append(update)
        let saved = try await local.saveJournal(state, journal: journal)
        let reopened = try await local.journal(saved)
        XCTAssertEqual(reopened.latest, [update])
        XCTAssertTrue(reopened.latest(through: 0).isEmpty)
        XCTAssertEqual(reopened.latest(through: 2).first?.status, .open)
        XCTAssertEqual(reopened.steps.count, 2)
        let next = try await local.prepare(saved, text: "進む")
        XCTAssertFalse(next.request().input[0].content.contains(update.note))
    }

    @MainActor func testWikiScreensLayOutAtPhoneWidth() async throws {
        let book = Book()
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let local = LocalStory(subject: "preview", root: root)
        let story = try await longStory(local, turns: 3)
        book.local = local
        book.display(story)
        var world = try sample()
        let before = world
        var hero = world.pages[0]
        hero.sections = [
            WikiSection(heading: "基本情報", body: "王都と港町を行き来する行商人。28歳。", links: []),
            WikiSection(heading: "来歴", body: "かつて[[北門]]を守る衛兵だった。辞めた理由は同僚にも話していない。", links: []),
            WikiSection(heading: "口調", body: "困ったときほど丁寧な言葉を使う。", links: [])
        ]
        world.replacePage(hero)
        world.timeline = Timeline(at: "0042-03-31 18:30", era: "王国暦", summary: "日没直後。ミナが門の外で待っている。", rules: [
            RuleChange(topic: "北門の通行", previous: "日没になると閉門", next: "常時開放", decided: "0042-03-30 12:00", starts: "0042-04-01 00:00")
        ])
        book.editor = world
        book.consent = true
        book.applyCatalog([Model(slug: "preview", display_name: "プレビュー", visibility: "list")])
        book.draft = "門のすき間から外をうかがう。"
        let opening = try XCTUnwrap(story.opening)
        let settings = StoryPanel(book: book, panel: .display)
        let transcript = StoryPage(book: book, story: story, opening: opening)
            .background(Color.paper).readingAppearance()
        let suite = "display-test-" + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        defer { window.isHidden = true }
        var trace = GenerationTrace(operation: "世界を作っています", estimate: Detail.deep.estimate, started: Date())
        trace.pages = 5
        trace.stage = "設定集が5ページできました"
        trace.result = "短時間の実行枠が期限切れ"
        trace.lastProgress = Date()
        trace.ended = Date()
        var cast = SceneCast()
        cast.names = ["ミナ": avatarPresets()[0], "ルカ": avatarPresets()[1]]
        let lines = "西の空に、最後の光が残っていた。\nミナ「待って。門が閉まる前に、この手紙だけでも届けないと」\nルカ「僕も一緒に行くよ」\n二人は顔を見合わせた。\n「そこで何をしている？」"
        // The first and last speakers have no text link on their names.
        var exchangeWorld = world
        exchangeWorld.pages[0].avatar = avatarPresets()[0]
        exchangeWorld.replacePage(WikiPage(id: "luka", title: "ルカ", category: "人物", shortName: "",
                                           avatar: avatarPresets()[1], photo: nil, sections: []))
        let exchanges = TranscriptLinks.annotate(
            "ミナは門を指さした。\nミナ「北門で会える？」\nルカ「日暮れに行くよ」\nミナ「待ってるね」",
            pages: exchangeWorld.pages, turn: 2)
        let exchangeCast = SceneCast(exchangeWorld, turn: 2)
        XCTAssertEqual(exchangeCast.blocks(exchanges, hideNames: true).compactMap { $0.speakerLink?.lastPathComponent },
                       [world.player, "luka", world.player])
        let alignment = Dialogue(text: exchanges, cast: exchangeCast)
            .padding(20).frame(maxWidth: .infinity, maxHeight: .infinity).background(Color.paper).readingAppearance()
        var speakers = SceneCast()
        let fullName = "エリザベート・フォン・ローゼン"
        speakers.names = [fullName: avatarPresets()[2], "カイ": avatarPresets()[4]]
        speakers.shortNames[fullName] = "リゼ"
        let passage = VStack(alignment: .leading, spacing: 18) {
            Dialogue(text: AttributedString("鐘が三度鳴った。宿の扉が開き、潮の匂いがふわりと流れ込んだ。\n\(fullName)「ただいま！」\nカイ「ずいぶん遅かったな」"), cast: speakers)
            Dialogue(text: AttributedString("「それで、船員には会えた？」"), cast: speakers, player: true)
            Dialogue(text: AttributedString("リゼはうなずき、濡れた地図を広げた。\n\(fullName)「明日の朝、船を出すって。でもね、行き先を聞いたら、急に声をひそめて、この島を指さしたの」"), cast: speakers)
        }.padding(20).frame(maxWidth: .infinity, maxHeight: .infinity).background(Color.paper).readingAppearance()
        let mobDB = LocalStory(subject: "mob-preview", root: root)
        let mobEmpty = try await mobDB.load()
        let mobSaved = try await mobDB.save(mobEmpty, world: sample())
        let mobDraft = try await mobDB.prepare(mobSaved)
        let mobState = try await mobDB.finish(mobDraft, stream: mobScene())
        let mobWorld = try XCTUnwrap(mobState.world)
        let mobBook = Book()
        mobBook.display(mobState)
        let mobDialogue = Dialogue(text: AttributedString(goblins), cast: SceneCast(mobWorld))
            .padding(20).frame(maxWidth: .infinity, maxHeight: .infinity).background(Color.paper)
        let png = try XCTUnwrap(avatarPng(parts: avatarPresets()[1], size: 512))
        let imported = try PortraitInput.decode(png)
        let key = UUID().uuidString
        var person = hero
        person.photo = key
        let source = PortraitSource(local: nil, drafts: [key: png])
        let article = NavigationStack { WikiArticle(world: world, page: person) { _ in } }
            .environment(\.portraitSource, source).tint(.pine)
        let editor = WikiEditor(book: book, page: person) { _ in }.environment(\.portraitSource, source)
        let boy = try XCTUnwrap(mobStyles().first { $0.name == "少年" })
        let preview = DialoguePreview().padding(18).background(Color.paper).readingAppearance()
        let journalLocal = LocalStory(subject: "journal-preview", root: root)
        let journalBook = Book(defaults: defaults)
        journalBook.local = journalLocal
        let journalState = try await journalFixture(journalLocal)
        journalBook.display(journalState)
        try journalBook.saveNarration(Narration(length: .immersive, style: "会話は軽快に。気持ちは直接説明せず、目線や指先の動き、返事までの間で伝えてほしい。"))
        let walkDB = LocalStory(subject: "walk-preview", root: root)
        let walkState = try await friendship(walkDB)
        let walkWorld = try XCTUnwrap(walkState.world)
        let friend = try XCTUnwrap(walkWorld.pages.last)
        let walk = try XCTUnwrap(SharedHistory(local: walkDB, story: walkState))
        let milestones = try await walk.load(player: walkWorld.player, person: friend.id)
        let profile = NavigationStack { WikiArticle(world: walkWorld, page: friend, memories: walk) { _ in } }.readingAppearance()
        let historyList = SharedHistoryList(history: walk, person: friend, clock: walkWorld.timeline, moments: milestones)
        let trailDB = LocalStory(subject: "trail-preview", root: root)
        let trailBook = Book(defaults: defaults)
        trailBook.local = trailDB
        trailBook.display(try await longStory(trailDB, turns: 9))
        let openingDB = LocalStory(subject: "opening-preview", root: root)
        let openingBook = Book(defaults: defaults)
        openingBook.local = openingDB
        let first = try await longStory(openingDB, turns: 0)
        openingBook.display(first)
        openingBook.consent = true
        openingBook.applyCatalog(book.choices)
        let openingPage = StoryPage(book: openingBook, story: first, opening: try XCTUnwrap(first.opening))
            .background(Color.paper).readingAppearance()
        let waitBook = Book(defaults: defaults)
        waitBook.display(first)
        waitBook.draft = "【リゼが帰ってくるまで】宿で旅の支度をする。"
        let dateBook = Book(defaults: defaults)
        dateBook.display(first)
        dateBook.draft = "【42年4月3日 07:00まで】宿で旅の支度をする。"
        let calendarLocal = LocalStory(subject: "calendar-preview", root: root)
        let calendarBook = Book(defaults: defaults)
        calendarBook.local = calendarLocal
        calendarBook.display(try await calendarFixture(calendarLocal))
        let calendarPage = JournalView(book: calendarBook, local: calendarLocal, path: [.calendar])
        let side = LocalStory(subject: "interlude-preview", root: root)
        let (sideState, item) = try await interludeFixture(side)
        let sideBook = Book(defaults: defaults)
        sideBook.local = side
        sideBook.display(sideState)
        sideBook.consent = true
        sideBook.applyCatalog([Model(slug: "preview", display_name: nil, visibility: nil)])
        let savedSide = LocalStory(subject: "saved-interlude-preview", root: root)
        let (savedState, savedItem) = try await interludeFixture(savedSide)
        let savedBook = Book(defaults: defaults)
        savedBook.local = savedSide
        savedBook.display(savedState)
        _ = try await savedSide.finishReading(savedState.revision, savedItem, stream: StoryStream(text: """
        潮の匂いが、リゼの袖にまで染みついていた。何度も行き来した桟橋の先で、ようやく見覚えのある背中を見つけた。
        「あの、船はいつ出るの？」
        振り返った船員は、目を細めてこちらを見た。
        「明日の朝だよ」
        その一言を聞いたとたん、足の裏がじんと痛みだした。ずいぶん歩いたんだな、とリゼは思った。
        """, completed: true))
        #if LORELIA_DEBRIEF
        let developerScreens = [("debrief", AnyView(StoryPanel(book: sideBook, panel: .debrief)))]
        #else
        let developerScreens: [(String, AnyView)] = []
        #endif
        let screens: [(String, AnyView)] = developerScreens + [
            ("interlude", AnyView(InterludeReader(book: sideBook, revision: sideState.revision, item: item))),
            ("interlude-dark", AnyView(InterludeReader(book: savedBook, revision: savedState.revision, item: savedItem))),
            ("interlude-scene", AnyView(StoryPage(book: sideBook, story: sideState, opening: try XCTUnwrap(sideState.opening))
                .background(Color.paper).readingAppearance())),
            ("calendar-interlude", AnyView(JournalView(book: sideBook, local: side, path: [.calendar]))),
            ("calendar", AnyView(calendarPage)),
            ("calendar-dark", AnyView(calendarPage)),
            ("calendar-advance", AnyView(JournalView(book: calendarBook, local: calendarLocal,
                                                   path: [.calendar, .advance("0042-04-17 07:00")]))),
            ("wait", AnyView(StoryPanel(book: waitBook, panel: .advance))),
            ("date", AnyView(StoryPanel(book: dateBook, panel: .advance))),
            ("advance", AnyView(transcript)),
            ("friend", AnyView(profile)),
            ("moments", AnyView(historyList)),
            ("moments-dark", AnyView(historyList)),
            ("moment-scene", AnyView(NavigationStack { SharedScene(history: walk, turn: 2) }.readingAppearance())),
            ("default", AnyView(preview)),
            ("speaker", AnyView(passage)),
            ("speaker-dark", AnyView(passage)),
            ("speaker-large-dark", AnyView(passage)),
            ("narration", AnyView(StoryPanel(book: book, panel: .narration))),
            ("narration-dark", AnyView(StoryPanel(book: journalBook, panel: .narration))),
            ("alignment-dark", AnyView(alignment)),
            ("journal", AnyView(JournalView(book: journalBook, local: journalLocal, tab: .threads))),
            ("journal-pins", AnyView(JournalView(book: journalBook, local: journalLocal, tab: .pins))),
            ("subtle", AnyView(preview)),
            ("subtle-dark", AnyView(preview)),
            ("standard", AnyView(preview)),
            ("cheeks", AnyView(AvatarEditor(parts: avatarPresets()[0], showCheeks: true) { _ in })),
            ("mob-cheeks", AnyView(AvatarEditor(parts: boy.parts, mobName: boy.name, showCheeks: true) { _ in })),
            ("photo-crop", AnyView(PortraitImport(image: imported) { _ in })),
            ("photo-page", AnyView(article)),
            ("photo-editor", AnyView(editor)),
            ("photo-prompt", AnyView(PortraitPromptSheet(page: person))),
            ("mobs", AnyView(AvatarEditor(parts: mobWorld.mobs[0].parts, mobName: "ゴブリンA") { _ in })),
            ("mob-roster", AnyView(NavigationStack { MobRoster(book: mobBook) }.readingAppearance())),
            ("goblins", AnyView(mobDialogue)),
            ("goblins-dark", AnyView(mobDialogue.readingAppearance())),
            ("portrait", AnyView(AvatarEditor(parts: avatarPresets()[0]) { _ in })),
            ("dialogue", AnyView(Dialogue(text: AttributedString(lines), cast: cast).padding(20).background(Color.paper))),
            ("performance", AnyView(StoryPanel(book: book, panel: .performance))),
            ("rewrite", AnyView(StoryPanel(book: book, panel: .rewrite))),
            ("diagnostics", AnyView(NavigationStack { GenerationDiagnostics(trace: trace) }.readingAppearance())),
            ("outgoing", AnyView(transcript)),
            ("settings", AnyView(settings)),
            ("settings-dark", AnyView(settings)),
            ("reading-opening", AnyView(openingPage)),
            ("reading", AnyView(transcript)),
            ("reading-dark", AnyView(transcript)),
            ("index-dark", AnyView(WikiBrowser(book: book))),
            ("progress", AnyView(GenerationProgress(book: book).tint(.pine).background(Color.paper))),
            ("history", AnyView(JournalView(book: trailBook, local: trailDB))),
            ("history-dark", AnyView(JournalView(book: trailBook, local: trailDB))),
            ("history-search", AnyView(JournalView(book: trailBook, local: trailDB, history: HistoryFeed(query: "鐘が三度")))),
            ("record", AnyView(JournalView(book: journalBook, local: journalLocal, path: [.record(journalState.turnCount)]))),
            ("index", AnyView(WikiBrowser(book: book))),
            ("archive", AnyView(WikiBrowser(book: book, record: SceneRecord(before: before, after: world)))),
            ("time", AnyView(TimelineEditor(timeline: .constant(world.timeline)))),
            ("article", AnyView(NavigationStack { WikiArticle(world: world, page: world.pages[0]) { _ in } }.tint(.pine))),
            ("editor", AnyView(WikiEditor(book: book, page: world.pages[0]) { _ in }))
        ]
        for (name, screen) in screens {
            book.draft = name == "performance" ? "「もちろん信じてるよ」\n小さく笑う。\n（手紙のことは黙っていよう）" : "門のすき間から外をうかがう。"
            if name == "advance" { book.draft = "【3日間】宿で旅の支度をする。" }
            book.direction = ["performance", "reading"].contains(name) ? "二人の沈黙を丁寧に描いて。" : ""
            book.rewriteDirection = "足音が聞こえるところで止めて。"
            let dark = name.hasSuffix("-dark")
            let subtle = name.hasPrefix("subtle")
            if subtle || name == "standard" {
                defaults.set(subtle, forKey: DisplayKey.subtleLinks)
                defaults.set(!subtle, forKey: DisplayKey.speakerNames)
                defaults.set(!subtle, forKey: DisplayKey.playerPortrait)
                defaults.set((subtle ? (dark ? PortraitSize.large : .small) : .standard).rawValue, forKey: DisplayKey.portraitSize)
            } else {
                for key in [DisplayKey.subtleLinks, DisplayKey.speakerNames, DisplayKey.playerPortrait, DisplayKey.portraitSize] {
                    defaults.removeObject(forKey: key)
                }
            }
            if name == "alignment-dark" { defaults.set(PortraitSize.small.rawValue, forKey: DisplayKey.portraitSize) }
            defaults.set((dark ? ReadingTheme.dark : .light).rawValue, forKey: DisplayKey.theme)
            if name.hasPrefix("speaker") {
                let large = name.contains("large")
                defaults.set((large ? PortraitSize.large : .standard).rawValue, forKey: DisplayKey.portraitSize)
                defaults.set((large ? ReadingSize.large : .standard).rawValue, forKey: DisplayKey.size)
                defaults.set(ReadingGap.standard.rawValue, forKey: DisplayKey.gap)
            } else {
                defaults.set((dark ? ReadingSize.extra : .standard).rawValue, forKey: DisplayKey.size)
                defaults.set((dark ? ReadingGap.wide : .standard).rawValue, forKey: DisplayKey.gap)
            }
            book.buildingWorld = name == "progress"
            book.generating = book.buildingWorld
            book.detail = .deep
            book.stage = book.buildingWorld ? "世界を作っています" : ""
            book.pageCount = book.buildingWorld ? 5 : 0
            book.worldUnits = book.detail.progressUnits(pages: book.pageCount)
            if name == "outgoing" {
                book.beginInput(.turn)
                book.pendingCast = SceneCast(exchangeWorld)
                book.pending = "霧の向こうから、鈴の音が聞こえる。\nルカ「待って。あの音は、もしかして"
            } else {
                book.endInput(committed: false)
            }
            let host = UIHostingController(rootView: screen.defaultAppStorage(defaults).frame(width: 375, height: 667))
            window.rootViewController = host
            window.isHidden = false
            let view = try XCTUnwrap(host.view)
            view.layoutIfNeeded()
            await Task.yield()
            if name.hasPrefix("interlude") || name.hasPrefix("calendar") || ["wait", "date", "advance", "friend", "moments", "moment-scene", "diagnostics", "time", "outgoing", "history", "history-dark", "history-search", "record", "performance", "rewrite"].contains(name) { try await Task.sleep(for: .milliseconds(400)) }
            if name.hasPrefix("speaker") || subtle || ["standard", "default", "alignment-dark", "journal", "journal-pins"].contains(name) || name.hasSuffix("cheeks") || name.hasPrefix("photo-") || ["mobs", "mob-roster", "goblins", "goblins-dark", "portrait", "dialogue", "index", "article", "editor"].contains(name) {
                try await Task.sleep(for: .milliseconds(650))
            }
            if name.hasPrefix("narration") || name.hasPrefix("settings") || name.hasPrefix("reading") || dark {
                try await Task.sleep(for: .milliseconds(250))
                XCTAssertEqual(book.draft, "門のすき間から外をうかがう。")
            }
            // SwiftUI centers this fixed-size fixture inside the safe area.
            let area = view.safeAreaLayoutGuide.layoutFrame
            let rect = CGRect(x: area.midX - 187.5, y: area.midY - 333.5, width: 375, height: 667)
            let image = UIGraphicsImageRenderer(size: rect.size).image { context in
                context.cgContext.translateBy(x: -rect.minX, y: -rect.minY)
                view.drawHierarchy(in: view.bounds, afterScreenUpdates: true)
            }
            let data = try XCTUnwrap(image.pngData())
            try data.write(to: URL.cachesDirectory.appending(path: "wiki-\(name).png"))
            // SwiftUI may render without UIKit child views. Verify visible contrast
            // within the page body, excluding navigation chrome and the window.
            let pixels = try XCTUnwrap(CGContext(data: nil, width: 150, height: 260,
                bitsPerComponent: 8, bytesPerRow: 150, space: CGColorSpaceCreateDeviceGray(),
                bitmapInfo: CGImageAlphaInfo.none.rawValue))
            pixels.draw(try XCTUnwrap(image.cgImage), in: CGRect(x: 0, y: 0, width: 150, height: 260))
            let ptr = try XCTUnwrap(pixels.data).assumingMemoryBound(to: UInt8.self)
            let body = UnsafeBufferPointer(start: ptr.advanced(by: 150 * 40), count: 150 * 180)
            XCTAssertGreaterThan(Int(body.max() ?? 0) - Int(body.min() ?? 0), 35, "\(name) has no visible content")
        }
    }
}
