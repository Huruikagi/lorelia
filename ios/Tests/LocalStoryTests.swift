import XCTest
@testable import Lorelia

final class LocalStoryTests: XCTestCase {
    private func scene(_ text: String) -> StoryStream {
        let data = #"{"at":"0042-03-31 18:00","summary":"雨の夜","entries":[],"rules":[]}"#
        return StoryStream(text: text + "\n【記録】\n" + data, completed: true)
    }

    func testSaveReopenAndContinueThroughRust() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let first = LocalStory(subject: "first", root: root)
        let emptyStory = try await first.load()
        let plan = try planWorld(idea: "灯台守の話", current: nil, detail: .rich, eraMode: .automatic)
        let payload = Service.Payload(model: "local", request: plan)
        XCTAssertTrue(payload.input[0].content.contains("灯台守"))
        XCTAssertFalse(payload.store)
        XCTAssertThrowsError(try parseWorld(text: "{}"))
        var world = try parseWorld(text: #"{"title":"夜の灯台","setting":"離島","player":"灯台守","pages":[{"category":"人物","title":"灯台守","sections":[{"heading":"来歴","body":"島の出身"}]},{"category":"人物","title":"船長","sections":[{"heading":"口調","body":"寡黙"}]}],"situation":"嵐の夜"}"#)
        XCTAssertTrue(world.complete)
        let draft = try await first.save(emptyStory, world: world)
        XCTAssertNil(draft.opening)
        world.pages[1].title = "郵便屋"
        let edited = try await first.save(draft, world: world)
        let opening = try await first.prepare(edited)
        let initial = opening.request()
        XCTAssertTrue(initial.input[0].content.contains("郵便屋"))
        XCTAssertFalse(initial.input[0].content.contains("船長"))
        let start = try await first.finish(opening, stream: scene("島に雨が降る。"))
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

        let prose = stream.text
        try stream.consume(#"{"type":"response.output_text.delta","delta":"\n【記録】\n{\"at\":\"0042-03-31 18:01\",\"summary\":\"応答を待つ\",\"entries\":[],\"rules\":[]}"}"#, seconds: 1.5)
        XCTAssertEqual(visibleScene(text: stream.text), prose)
        try stream.consume(#"{"type":"response.completed","response":{"status":"completed"}}"#, seconds: 2)
        let saved = try await first.finish(turn, stream: stream)
        let second = LocalStory(subject: "second", root: root)
        let separate = try await second.load()
        XCTAssertTrue(separate.messages.isEmpty)
        XCTAssertNil(separate.world)

        let reopened = LocalStory(subject: "first", root: root)
        let restored = try await reopened.load()
        XCTAssertEqual(restored.revision, saved.revision)
        XCTAssertEqual(restored.world?.pages, world.pages)
        XCTAssertEqual(restored.world?.timeline.summary, "応答を待つ")
        XCTAssertEqual(restored.opening, "島に雨が降る。")
        XCTAssertEqual(restored.messages.map(\.content), ["待って！", prose])
        let next = try await reopened.prepare(restored, text: "呼びかける")
        let continued = Service.Payload(model: "local", request: next.request())
        XCTAssertEqual(continued.instructions, initial.instructions)
        XCTAssertEqual(continued.input.map(\.role), ["user", "assistant", "user", "assistant", "user"])
        XCTAssertTrue(continued.input[0].content.contains("応答を待つ"))
        XCTAssertEqual(continued.input.dropFirst().map(\.content), ["島に雨が降る。", "待って！", prose, "呼びかける"])

        let reset = try await first.apply(.deleteWorld, to: saved)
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

    @MainActor func testSwitchCopySaveAndRegenerate() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let db = LocalStory(subject: "demo", root: root)
        let pages = ["船長", "水夫", "行商人"].map {
            WikiPage(id: UUID().uuidString, title: $0, category: "人物", shortName: "", avatar: [], photo: nil, sections: [
                WikiSection(heading: "来歴", body: "一行目\n二行目", links: [])
            ])
        }
        let world = World(title: "港", setting: "海辺", player: pages[0].id, pages: pages, situation: "入港", notes: "", timeline: .blank, mobs: [])
        let initial = try await db.load()
        let draft = try await db.apply(.create(world), to: initial)
        let start = try await db.prepare(draft)
        let opened = try await db.finish(start, stream: scene("港が見えた。"))
        let saved = try await db.apply(.save("出発前"), to: opened)
        let id = try XCTUnwrap(saved.worldId)
        let saves = try await db.list(savesFor: id)
        let save = try XCTUnwrap(saves.first)
        let play = try await db.prepare(saved, text: "出発する")
        let played = try await db.finish(play, stream: scene("出港した。"))
        let archived = try await db.archive(played, turn: 1)
        XCTAssertEqual(archived.before, opened.world)
        XCTAssertEqual(archived.after, played.world)
        let retry = try await db.prepare(played, rewrite: true)
        let request = directScene(request: retry.request(), acting: .playerOnly, mismatch: .ask,
                                  narration: Narration(length: .balanced, style: "台詞中心"), direction: "")
        XCTAssertTrue(request.instructions.contains("400〜600字"))
        XCTAssertTrue(request.input[0].content.contains("台詞中心"))
        XCTAssertEqual(request.input.last?.content, "出発する")
        XCTAssertTrue(request.instructions.contains("【確認】"))
        XCTAssertEqual(SceneGeneration.clarification("【確認】本当に？"), "本当に？")
        XCTAssertNil(SceneGeneration.clarification("「確認する」"))
        let changed = try await db.finish(retry, stream: scene("風が吹いた。"))
        XCTAssertEqual(changed.messages.count, 2)
        let copy = try await db.apply(.select(id, copy: true), to: changed)
        XCTAssertNil(copy.opening)
        var editor = try XCTUnwrap(copy.world)
        editor.player = pages[2].id
        XCTAssertEqual(editor.role, "行商人")
        XCTAssertEqual(editor.people.count, 3)
        XCTAssertEqual(editor.page(pages[0].id)?.title, "船長")
        let edited = try await db.save(copy, world: editor)
        let list = try await db.list(savesFor: nil)
        XCTAssertEqual(list.count, 2)
        let original = try await db.apply(.select(id, copy: false), to: edited)
        XCTAssertEqual(original.messages.last?.content, "風が吹いた。")
        let restored = try await db.apply(.load(save.id), to: original)
        XCTAssertEqual(restored.world, opened.world)
        XCTAssertTrue(restored.messages.isEmpty)
        let suggestions = try await db.suggestions(restored)
        XCTAssertEqual(suggestions.input.count, 3)
        XCTAssertEqual(try parseSuggestions(text: #"["聞く","走る","待つ"]"#).count, 3)
        let resumed = try await db.load()
        XCTAssertEqual(restored.revision, resumed.revision)
    }
}
