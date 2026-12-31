import XCTest
@testable import Lorelia

final class LocalStoryTests: XCTestCase {
    func testSaveReopenAndContinueThroughRust() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let first = LocalStory(subject: "first", root: root)
        let start = try await first.load()
        let turn = try await first.prepare(start, text: "待って！")
        var stream = StoryStream()
        try stream.consume(#"{"type":"response.output_text.delta","delta":"門の向こうに灯りが見えた。"}"#, seconds: 1)
        do {
            _ = try await first.finish(turn, stream: stream)
            XCTFail("A partial response should not be persisted")
        } catch is Failure {}
        let interrupted = try await first.load()
        XCTAssertEqual(interrupted.revision, start.revision)
        XCTAssertTrue(interrupted.messages.isEmpty)

        try stream.consume(#"{"type":"response.completed","response":{"status":"completed"}}"#, seconds: 2)
        let saved = try await first.finish(turn, stream: stream)
        let second = LocalStory(subject: "second", root: root)
        let separate = try await second.load()
        XCTAssertTrue(separate.messages.isEmpty)

        let reopened = LocalStory(subject: "first", root: root)
        let restored = try await reopened.load()
        XCTAssertEqual(restored.revision, saved.revision)
        XCTAssertEqual(restored.messages.map(\.content), ["待って！", stream.text])
        let next = try await reopened.prepare(restored, text: "呼びかける")
        XCTAssertEqual(next.input().map(\.role), ["user", "assistant", "user"])
        XCTAssertEqual(next.input().map(\.content), ["待って！", stream.text, "呼びかける"])

        let reset = try await first.reset(saved)
        XCTAssertTrue(reset.messages.isEmpty)
        do {
            _ = try await reopened.finish(next, stream: stream)
            XCTFail("A late response should not undo reset")
        } catch StoryError.Conflict {}
        let empty = try await reopened.load()
        XCTAssertEqual(empty.revision, reset.revision)
        let other = try await second.load()
        XCTAssertEqual(other.revision, separate.revision)
    }
}
