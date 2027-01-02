import XCTest
@testable import Lorelia

final class BranchTests: XCTestCase {
    @MainActor func testPreviewIsReadOnlyAndBranchAlwaysUsesSelectedFrame() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let local = LocalStory(subject: "preview", root: root)
        let state = try await StoryFixtures.longStory(local, turns: 32)
        var edited = try XCTUnwrap(state.world)
        edited.title = "後日の改題"
        edited.notes = "書き足した情報"
        let original = try await local.save(state, world: edited)
        let book = Book()
        book.local = local
        book.display(original)
        book.draft = "考え中"
        let opening = try await BranchPoint.load(local: local, story: original, turn: 0)
        XCTAssertEqual(opening.nextInput, "ターン1")
        XCTAssertEqual(opening.reply, original.opening)
        let point = try await BranchPoint.load(local: local, story: original, turn: 1)
        XCTAssertEqual(point.nextInput, "ターン2")
        XCTAssertEqual(point.title, "王都の夜")
        XCTAssertTrue(point.reply.contains("鐘が三度"))
        let unchanged = try await local.load()
        XCTAssertEqual(unchanged.revision, original.revision)
        XCTAssertEqual(book.draft, "考え中")
        let fork = try await local.apply(.branch(point.turn, "約束の夜"), to: original)
        book.display(fork)
        XCTAssertTrue(book.reading)
        XCTAssertTrue(book.draft.isEmpty)
        XCTAssertEqual(fork.turnCount, 1)
        XCTAssertEqual(fork.world?.title, point.title)
        XCTAssertEqual(fork.world?.notes, "")
        XCTAssertEqual(fork.messages.last?.content, point.reply)
        let reopened = LocalStory(subject: "preview", root: root)
        let saved = try await reopened.load()
        XCTAssertEqual(saved.worldId, fork.worldId)
        let books = try await reopened.list(savesFor: nil)
        XCTAssertEqual(books.count, 2)
        XCTAssertEqual(books.first { $0.id == fork.worldId }?.branchName, "約束の夜")
        XCTAssertEqual(books.first { $0.id == fork.worldId }?.branchTurn, 1)
        let next = try await reopened.prepare(saved, text: "別の選択")
        XCTAssertFalse(next.request().input.contains { $0.content.contains("馬の足音") || $0.content.contains("約束の夜") })
        let new = try await reopened.finish(next, stream: StoryStream(text: """
            ゆっくりと門を閉じた。
            【記録】
            {"at":"0042-03-31 18:31","summary":"門の前","entries":[],"rules":[]}
            """, completed: true))
        XCTAssertEqual(new.turnCount, 2)
        let back = try await reopened.apply(.select(try XCTUnwrap(original.worldId), copy: false), to: new)
        XCTAssertEqual(back.world, edited)
        XCTAssertEqual(back.turnCount, 32)
    }

    func testInterludesStayIndependentAndEarlierBranchesExcludeThem() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let local = LocalStory(subject: "interlude", root: root)
        let (source, report) = try await StoryFixtures.interlude(local)
        let fork = try await local.apply(.branch(1, ""), to: source)
        let reportText = "波止場の影で、リゼは潮風に耳を澄ませた。"
        _ = try await local.finishReading(fork.revision, report, stream: StoryStream(text: reportText, completed: true))
        let back = try await local.apply(.select(try XCTUnwrap(source.worldId), copy: false), to: fork)
        let originalText = try await local.reading(back.revision, report)
        XCTAssertNil(originalText)
        let restored = try await local.apply(.deleteWorld, to: back)
        let copied = try await local.reading(restored.revision, report)
        XCTAssertEqual(copied, reportText)
        let earlier = try await local.apply(.branch(0, ""), to: restored)
        let reports = try await local.interludes(earlier.revision, first: 0, through: 9)
        XCTAssertTrue(reports.isEmpty)
    }
}
