import XCTest
import SwiftUI
import UIKit
@testable import Lorelia

final class DialogueTests: XCTestCase {
    func testPortraitsRespectSpeakersAndKeepTermLinks() throws {
        var world = try StoryFixtures.sample()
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
        XCTAssertEqual(blocks.map { $0.speaker?.parts }, [nil, presets[0], presets[1], nil])
        XCTAssertEqual(blocks[1].text.runs.compactMap { $0.link?.path }, ["/1/" + world.player, "/1/" + guest.id])
        XCTAssertNil(cast.speaker("ミナ「行こう」と言った。"))
        XCTAssertNil(cast.speaker("ルカ「はい」ミナ「えっ」"))
        XCTAssertNil(cast.speaker("北門「風」"))
        guest.id = UUID().uuidString
        world.replacePage(guest)
        XCTAssertNil(SceneCast(world).speaker("ルカ「どっち？」"))
        XCTAssertEqual(cast.speaker("ルカ「僕だ」")?.parts, presets[1])
    }

    func testAmbiguousNameKeepsThePlayerButDoesNotAttachAPortraitToDialogue() throws {
        var world = try StoryFixtures.sample()
        world.pages[0].shortName = "ミー"
        var twin = world.pages[0]
        twin.id = "twin"
        twin.shortName = "別人"
        world.replacePage(twin)
        let cast = SceneCast(world, turn: 4)
        XCTAssertEqual(cast.player?.caption, "ミー")
        XCTAssertEqual(cast.player?.link?.lastPathComponent, world.player)
        XCTAssertNil(cast["ミナ"])
        let raw = AttributedString("ミナ「やあ」")
        XCTAssertEqual(cast.blocks(raw, hideNames: true).first?.text, raw)
    }

    func testSharedCaptionsNeverIdentifySpeakers() throws {
        var world = try StoryFixtures.sample()
        world.pages[0].shortName = "ミー"
        var guest = world.pages[0]
        guest.id = "mia"
        guest.title = "ミア"
        world.replacePage(guest)
        let cast = SceneCast(world, turn: 2)
        XCTAssertEqual([cast["ミナ"]?.caption, cast["ミア"]?.caption], ["ミー", "ミー"])
        XCTAssertNil(cast.speaker("ミー「どっち？」"))
        let lines = "ミナ：「ミア！」\nミア「ミナ、こっち"
        let blocks = cast.blocks(AttributedString(lines), hideNames: true, streaming: true)
        XCTAssertEqual(blocks.compactMap { $0.speaker?.link?.lastPathComponent }, [world.player, guest.id])
        XCTAssertEqual(blocks.map { String($0.text.characters) }, ["「ミア！」", "「ミナ、こっち"])
        var later = world
        later.pages[0].title = "別人"
        later.pages[0].shortName = "秘密"
        XCTAssertEqual(SceneCast(world, roster: later).player?.shortName, "ミー")
    }

    func testPortraitLinksAreIndependentOfNameVisibilityAndTextLinks() throws {
        var world = try StoryFixtures.sample()
        let raw = "  ミナ ： 「北門へ急いで、ミナ！」\nミナ:「走って」\nミナが走る。\n旅人「誰？」"
        let links = TranscriptLinks.annotate(raw, pages: world.pages, turn: 7)
        let cast = SceneCast(world, turn: 7)
        let path = "/7/" + world.player
        XCTAssertEqual(cast.player?.link?.path, path)
        for style in TermStyle.allCases {
            let styled = style.apply(to: links)
            let blocks = cast.blocks(styled, hideNames: true)
            XCTAssertEqual(blocks.count, 3)
            guard blocks.count == 3 else { return }
            XCTAssertEqual(blocks[0].speaker?.name, "ミナ")
            XCTAssertEqual(String(blocks[0].text.characters), "「北門へ急いで、ミナ！」")
            XCTAssertEqual(String(blocks[1].text.characters), "「走って」")
            XCTAssertEqual(blocks[1].speaker?.link?.path, path)
            XCTAssertEqual(String(blocks[2].text.characters), "ミナが走る。\n旅人「誰？」")
            XCTAssertEqual(blocks[0].speaker?.link?.path, path)
            XCTAssertEqual(cast.blocks(styled).compactMap { $0.speaker?.link?.path }, [path, path])
            let inside = blocks[0].text.runs.compactMap { $0.link?.path }
            XCTAssertEqual(inside, style == .off ? [] : ["/7/" + world.pages[1].id])
            XCTAssertEqual(styled.runs.contains { $0.underlineStyle != nil }, style == .standard)
        }
        let prose = TranscriptLinks.annotate("ミナが笑う。\nミナ「北門へ」", pages: world.pages, turn: 7)
        XCTAssertEqual(cast.blocks(prose, hideNames: true).last?.speaker?.link?.path, path)
        XCTAssertEqual(String(links.characters), raw)
        XCTAssertEqual(cast.blocks(links).map { String($0.text.characters) }.joined(separator: "\n"), raw)
        var twin = world.pages[0]
        twin.id = UUID().uuidString
        world.replacePage(twin)
        let ambiguous = SceneCast(world, turn: 7).blocks(links, hideNames: true)
        XCTAssertEqual(ambiguous.count, 1)
        XCTAssertNil(ambiguous.first?.speaker?.link)
        XCTAssertEqual(ambiguous.first?.text, links)
    }

    func testStreamingDialogueRecognizesOnlyTheOpenTailWithoutEditingIt() throws {
        var world = try StoryFixtures.sample()
        world.pages[0].photo = "custom-photo"
        world.mobs = [MobPortrait(name: "門番", parts: try XCTUnwrap(mobStyles().first).parts)]
        let cast = SceneCast(world)
        for suffix in ["「", "：「ま", " : 「待って", "「待って」"] {
            let text = AttributedString("霧の中。\nミナ" + suffix)
            let blocks = cast.blocks(text, hideNames: true, streaming: true)
            XCTAssertEqual(blocks.count, 2)
            let last = try XCTUnwrap(blocks.last)
            XCTAssertEqual(last.speaker?.parts, world.pages[0].portraitParts)
            XCTAssertEqual(last.speaker?.photo, "custom-photo")
            XCTAssertNil(last.speaker?.link)
            XCTAssertEqual(String(last.text.characters), String(suffix.drop(while: { $0 != "「" })))
            XCTAssertEqual(String(cast.blocks(text, streaming: true).last!.text.characters), "ミナ" + suffix)
        }
        let text = AttributedString("ミナ「はい」\n門番「待て")
        XCTAssertEqual(cast.blocks(text, streaming: true).last?.speaker?.mob, world.mobs.first)
        XCTAssertNil(cast.blocks(text).last?.speaker?.mob)
        XCTAssertEqual(cast.blocks(AttributedString("ミナ「はい」\n門番「待て」")).last?.speaker?.mob, world.mobs.first)
        for raw in ["ミナ", "ミナが「", "「誰", "旅人「", "ミナ「はい」と答える", "ミナ「未完\n地の文", "ミナ「「"] {
            let blocks = cast.blocks(AttributedString(raw), hideNames: true, streaming: true)
            XCTAssertTrue(blocks.allSatisfy { $0.speaker == nil }, raw)
            XCTAssertEqual(blocks.first?.text, AttributedString(raw))
        }
        var twin = world.pages[0]
        twin.id = UUID().uuidString
        world.pages.append(twin)
        XCTAssertNil(SceneCast(world).blocks(AttributedString("ミナ「"), streaming: true).first?.speaker?.parts)
    }

    func testStreamingCastFollowsRewriteAndRollingHistory() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let local = LocalStory(subject: "stream", root: root)
        let prior = try await StoryFixtures.longStory(local, turns: 20)
        let old = try await local.termLinks(prior)
        let turn = try await local.prepare(prior, text: "草むらを覗く")
        let saved = try await local.finish(turn, stream: StoryFixtures.mobScene())
        let current = old.committing(saved, after: prior)
        let loaded = try await local.termLinks(saved)
        XCTAssertEqual(current.casts, loaded.casts)
        XCTAssertNil(current.casts[-1])
        XCTAssertNotNil(current.casts[39]?["ゴブリンA"]?.mob)
        let retry = try await local.prepare(saved, rewrite: true)
        let before = SceneCast(retry.startingWorld())
        XCTAssertNil(before.speaker("ゴブリンA「またな」"))
        let corrected = try await local.finish(retry, stream: StoryStream(text: """
        ミナ「ここには誰もいない」
        【記録】
        {"at":"0042-03-31 18:31","summary":"草むら","entries":[],"rules":[]}
        """, completed: true))
        let replaced = current.committing(corrected, after: saved)
        XCTAssertNil(replaced.casts[39]?["ゴブリンA"]?.mob)
        XCTAssertEqual(replaced.casts[39]?.speaker("ミナ「はい」")?.parts, before.player?.parts)
        XCTAssertEqual(replaced.casts[37]?.player?.link, current.casts[37]?.player?.link)
    }

    @MainActor func testTappablePortraitsKeepTheSameRowSize() async throws {
        let suite = "portrait-layout-" + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let world = try StoryFixtures.sample()
        let cast = SceneCast(world)
        let line = "ミナ「はい」"
        let linked = TranscriptLinks.annotate(line, pages: world.pages, turn: 1)
        let linkedCast = SceneCast(world, turn: 1)
        XCTAssertNotNil(linkedCast.blocks(linked, hideNames: true).first?.speaker?.link)
        let mob = MobPortrait(name: "ミナ", parts: avatarPresets()[0])
        let editable = SceneCast(speakers: [SceneSpeaker(name: mob.name, parts: mob.parts, mob: mob)])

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
                    var person = try XCTUnwrap(linkedCast["ミナ"])
                    person.shortName = "エリザベート・フォン・ローゼン"
                    let long = SceneCast(speakers: [person])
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
        let initial = try await StoryFixtures.longStory(db, turns: 0)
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
        XCTAssertEqual(links.casts[-1]?.player?.parts, old)
        let history = try await reopened.sceneCast(state, turn: 0)
        XCTAssertEqual(history["ミナ"]?.link?.path, "/0/" + world.player)
        XCTAssertEqual(history.player?.link, links.casts[-1]?.player?.link)
        XCTAssertEqual(links.casts[-1]?.player?.shortName, "みーちゃん")
        XCTAssertEqual(history["ミナ"]?.shortName, "みーちゃん")
        world.pages[0].shortName = ""
        let cleared = try await reopened.save(state, world: world)
        let refreshed = try await reopened.sceneCast(cleared, turn: 0)
        XCTAssertNil(refreshed["ミナ"]?.shortName)
        let data = try XCTUnwrap(avatarPng(parts: old, size: 120))
        XCTAssertEqual(UIImage(data: data)?.size.width, 120)
    }

    func testMobRosterAndPreviousSceneColors() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let db = LocalStory(subject: "mob", root: root)
        let empty = try await db.load()
        let draft = try await db.save(empty, world: StoryFixtures.sample())
        let pending = try await db.prepare(draft)
        let first = try await db.finish(pending, stream: StoryFixtures.mobScene())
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
        let second = try await db.finish(turn, stream: StoryFixtures.mobScene())
        var latest = try XCTUnwrap(second.world)
        latest.mobs[0].parts[1] = 4
        _ = try await db.save(second, world: latest)
        let reopened = LocalStory(subject: "mob", root: root)
        let state = try await reopened.load()
        let links = try await reopened.termLinks(state, terms: false)
        let history = try await reopened.sceneCast(state, turn: 0)
        XCTAssertEqual(links.casts[-1]?[a.name]?.mob, a)
        XCTAssertEqual(history[a.name]?.mob, a)
        XCTAssertEqual(links.casts[1]?[a.name]?.mob, latest.mobs[0])
        let blocks = history.blocks(AttributedString(StoryFixtures.goblins))
        XCTAssertEqual(blocks.compactMap { $0.speaker?.mob }, world.mobs)
        XCTAssertEqual(blocks.count, 5)
        XCTAssertTrue(blocks.allSatisfy { $0.speaker?.link == nil })
        var person = latest.pages[0]
        person.title = a.name
        latest.replacePage(person)
        XCTAssertNil(SceneCast(latest)[a.name]?.mob)
        XCTAssertEqual(SceneCast(latest).speaker("ゴブリンA「どうも」")?.parts, person.portraitParts)
    }
}
