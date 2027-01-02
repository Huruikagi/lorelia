import XCTest
@testable import Lorelia

final class StoryHistoryTests: XCTestCase {
    func testSharedHistoryFollowsTheArchiveCutoff() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let local = LocalStory(subject: "walk", root: root)
        let state = try await StoryFixtures.friendship(local)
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

    func testOpeningUsesArchivedNamesAndRecap() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let local = LocalStory(subject: "archive", root: root)
        let state = try await StoryFixtures.longStory(local, turns: 0)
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
        let state = try await StoryFixtures.longStory(local, turns: 35)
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
        let request = try await local.lookup(next, response: "【検索】[\"鐘\"]").request
        XCTAssertTrue(request.input[0].content.contains("鐘が三度"))
        XCTAssertEqual(request.input.last?.content, "合図を思い出す")
        let check = try await local.load()
        XCTAssertEqual(state.revision, check.revision)
    }

    func testJournalKeepsSceneAndPrivateNotesSeparate() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let local = LocalStory(subject: "journal", root: root)
        let state = try await StoryFixtures.journal(local)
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
}
