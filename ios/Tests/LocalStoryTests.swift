import XCTest
@testable import Lorelia

final class LocalStoryTests: XCTestCase {
    func testSaveReopenAndContinueThroughRust() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let first = LocalStory(subject: "first", root: root)
        let emptyStory = try await first.load()
        let plan = try planWorld(idea: "灯台守の話", current: nil)
        let payload = Service.Payload(model: "local", request: plan)
        XCTAssertTrue(payload.input[0].content.contains("灯台守"))
        XCTAssertFalse(payload.store)
        XCTAssertThrowsError(try parseWorld(text: "{}"))
        var world = try parseWorld(text: #"{"title":"夜の灯台","setting":"離島","player":"灯台守","cast":"船長","situation":"嵐の夜"}"#)
        XCTAssertTrue(world.complete)
        let draft = try await first.save(emptyStory, world: world)
        XCTAssertNil(draft.opening)
        world.cast = "郵便屋"
        let edited = try await first.save(draft, world: world)
        let opening = try await first.prepare(edited)
        let initial = opening.request()
        XCTAssertTrue(initial.input[0].content.contains("郵便屋"))
        XCTAssertFalse(initial.input[0].content.contains("船長"))
        let start = try await first.finish(opening, stream: StoryStream(text: "島に雨が降る。", completed: true))
        XCTAssertTrue(start.messages.isEmpty)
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
        XCTAssertNil(separate.world)

        let reopened = LocalStory(subject: "first", root: root)
        let restored = try await reopened.load()
        XCTAssertEqual(restored.revision, saved.revision)
        XCTAssertEqual(restored.world, world)
        XCTAssertEqual(restored.opening, "島に雨が降る。")
        XCTAssertEqual(restored.messages.map(\.content), ["待って！", stream.text])
        let next = try await reopened.prepare(restored, text: "呼びかける")
        let continued = Service.Payload(model: "local", request: next.request())
        XCTAssertEqual(continued.instructions, initial.instructions)
        XCTAssertEqual(continued.input.map(\.role), ["user", "assistant", "user", "assistant", "user"])
        XCTAssertEqual(continued.input.map(\.content), [initial.input[0].content, "島に雨が降る。", "待って！", stream.text, "呼びかける"])

        let reset = try await first.reset(saved)
        XCTAssertTrue(reset.messages.isEmpty)
        XCTAssertNil(reset.world)
        XCTAssertNil(reset.opening)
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
