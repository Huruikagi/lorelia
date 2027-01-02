import XCTest
@testable import Lorelia

@MainActor
final class DreamTests: XCTestCase {
    private let result = StoryStream(text: #"{"focus":["門番との約束を大切にする"],"ideas":[{"idea":"商人の荷物に古い印があるかもしれない","tags":["港"],"cues":["焚き火"]}]}"#, completed: true)

    func testPrivatePlanningPreservesDraftAndAllowsEmptyAndFailedGenerations() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let local = LocalStory(subject: "dream", root: root)
        let initial = try await StoryFixtures.friendship(local)
        let defaults = try XCTUnwrap(UserDefaults(suiteName: UUID().uuidString))
        let book = Book(defaults: defaults)
        book.local = local
        book.display(initial)
        book.draft = "まだ送らない"
        let original = book.editor
        book.editor.pages[1].sections[0].body = "編集中"
        XCTAssertEqual(book.dreams.frequency, .manual)
        XCTAssertNil(book.dreams.start(initial, local: local, manual: false) { _ in self.result })
        let failed = book.dreams.start(initial, local: local, manual: true) { _ in
            StoryStream(text: "途中", completed: false)
        }
        await failed?.value
        XCTAssertFalse(book.busy)
        XCTAssertTrue(book.error.isEmpty)
        var calls = 0
        let task = book.dreams.start(initial, local: local, manual: true) { request in
            calls += 1
            XCTAssertTrue(request.input[0].content.contains("明日は交代勤務"))
            XCTAssertFalse(request.input[0].content.contains("編集中"))
            return self.result
        }
        await task?.value
        XCTAssertEqual(calls, 1)
        XCTAssertEqual(book.editor.pages[1].sections[0].body, "編集中")
        XCTAssertEqual(book.draft, "まだ送らない")
        let current = try await local.load()
        XCTAssertEqual(current.world, original)
        XCTAssertEqual(current.revision, initial.revision)
        let turn = try await local.prepare(current, text: "焚き火のそばに座る")
        XCTAssertTrue(turn.request().input[0].content.contains("古い印"))
        let suggestions = try await local.suggestions(current)
        XCTAssertFalse(suggestions.input.contains { $0.content.contains("古い印") })
        let duplicate = book.dreams.start(initial, local: local, manual: true) { _ in
            XCTFail("Duplicate plan")
            return self.result
        }
        await duplicate?.value
        book.dreams.choose(.standard)
        book.dreams.show(false)
        let other = Book(defaults: defaults)
        other.local = local
        XCTAssertEqual(other.dreams.frequency, .standard)
        XCTAssertFalse(other.dreams.visible)
    }

    func testDelayedDreamNeverBlocksCommitOrUsesAnObsoleteResult() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let local = LocalStory(subject: UUID().uuidString, root: root)
        let start = try await StoryFixtures.longStory(local, turns: 15)
        let book = Book()
        book.local = local
        book.display(start)
        book.dreams.choose(.standard)
        var resume: CheckedContinuation<Void, Never>?
        let task = book.dreams.start(start, local: local, manual: false) { _ in
            await withCheckedContinuation { resume = $0 }
            return self.result
        }
        for _ in 0..<100 where resume == nil { try await Task.sleep(for: .milliseconds(5)) }
        XCTAssertTrue(book.dreams.active)
        XCTAssertFalse(book.busy)
        XCTAssertNil(book.dreams.start(start, local: local, manual: true) { _ in self.result })
        let turn = try await local.prepare(start, text: "門の外へ出る")
        let saved = try await local.finish(turn, stream: StoryStream(text: """
        街道に出た。
        【記録】
        {"at":"0042-04-10 07:00","summary":"街道","rules":[],"entries":[]}
        """, completed: true))
        book.updateStory(saved)
        resume?.resume()
        await task?.value
        XCTAssertFalse(book.dreams.active)
        let next = try await local.prepare(saved, text: "港へ")
        XCTAssertFalse(next.request().input[0].content.contains("古い印"))
        XCTAssertEqual(saved.turnCount, 16)
    }
}
