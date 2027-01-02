import XCTest
@testable import Lorelia

extension StoryFixtures {
    static func expansion(_ world: World) -> StoryStream {
        StoryStream(text: """
        {"pages":[
          {"title":"鐘楼守のルカ","category":"人物","short_name":"ルカ","avatar":[0,0,0,0,0,0,0,0,0,0,0,0],"sections":[{"heading":"仕事","body":"[[北門]]の鐘を鳴らす。[[月影市]]の日だけは、朝と夕方に二度ずつ鳴らす。"}]},
          {"title":"月影市","category":"歴史・文化","sections":[{"heading":"風習","body":"満月の夜、北門の石畳に小さな古道具の店が並ぶ。"}]}],
         "additions":[
          {"id":"\(world.pages[1].id)","heading":"歴史","body":"かつて、門の下では旅人が満月の夜に古道具を交換していた。今の[[月影市]]の始まりだ。"},
          {"id":"\(world.pages[0].id)","heading":"交友","body":"門番の頃に[[鐘楼守のルカ]]と知り合った。"}]}
        """, completed: true)
    }
}

final class ExpansionTests: XCTestCase {
    @MainActor func testExpansionIsEditableUntilSavedAndCannotChangePastScenes() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let local = LocalStory(subject: "expansion", root: root)
        let state = try await StoryFixtures.longStory(local, turns: 1)
        let book = Book()
        book.display(state)
        book.screen = .settings
        book.draft = "まだ送らない台詞"
        book.editor.pages[1].sections[0].body = "書きかけの歴史"
        let base = book.editor
        let source = ExpansionSource(world: base, story: state, mode: .focus(id: base.pages[1].id))
        let request = try source.request()
        XCTAssertTrue(request.input[0].content.contains("書きかけの歴史"))
        XCTAssertTrue(request.input[0].content.contains("鐘が三度"))
        XCTAssertFalse(request.input[0].content.contains(book.draft))
        let review = try source.preview(StoryFixtures.expansion(base))
        XCTAssertEqual(review.focus?.title, "北門")
        XCTAssertEqual(review.newPages.map(\.title), ["鐘楼守のルカ", "月影市"])
        let after = review.proposal.world
        let link = after.wikiText(after.pages[1].sections[0], body: review.proposal.additions[0].body)
        XCTAssertEqual(link.runs.compactMap { $0.link?.lastPathComponent }, [after.pages[3].id])
        XCTAssertFalse(String(link.characters).contains("書きかけの歴史"))
        XCTAssertEqual(book.editor, base)
        try review.adopt(into: book)
        XCTAssertTrue(book.unsaved)
        XCTAssertEqual(book.draft, "まだ送らない台詞")
        XCTAssertTrue(book.editor.pages[1].sections[0].body.hasPrefix("書きかけの歴史\n\n"))
        XCTAssertEqual(book.editor.pages[1].sections[0].links.first?.target, book.editor.pages[3].id)
        let unchanged = try await local.load()
        XCTAssertEqual(unchanged, state)
        book.editor.pages[3].sections[0].body += "雨天は休み。"
        let saved = try await local.save(state, world: book.editor)
        let reopened = LocalStory(subject: "expansion", root: root)
        let latest = try await reopened.load()
        XCTAssertEqual(latest, saved)
        XCTAssertEqual(latest.messages, state.messages)
        XCTAssertEqual(latest.opening, state.opening)
        XCTAssertEqual(latest.turnCount, state.turnCount)
        XCTAssertEqual(latest.world?.timeline, state.world?.timeline)
        let history = try await reopened.archive(latest, turn: 1)
        XCTAssertEqual(history.after, state.world)
        let next = try await reopened.prepare(latest, text: "月影市へ行く")
        XCTAssertTrue(next.request().input[0].content.contains("雨天は休み"))
    }

    @MainActor func testBeforeOpeningKeepsEditsOnFailureDiscardAndStaleAdoption() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let local = LocalStory(subject: "before", root: root)
        let empty = try await local.load()
        let state = try await local.save(empty, world: StoryFixtures.sample())
        let book = Book()
        book.display(state)
        book.editor.setting += "。手書きのルール。"
        let base = book.editor
        let source = ExpansionSource(world: base, story: state, mode: .broaden)
        XCTAssertFalse(try source.request().input[0].content.contains("直近の本編"))
        let valid = StoryFixtures.expansion(base)
        var partial = valid
        partial.completed = false
        XCTAssertThrowsError(try source.preview(partial))
        XCTAssertThrowsError(try source.preview(StoryStream(text: "{}", completed: true)))
        let review = try source.preview(valid)
        XCTAssertNil(review.focus)
        XCTAssertEqual(book.editor, base)
        book.editor.title = "手動で変更"
        XCTAssertThrowsError(try review.adopt(into: book))
        XCTAssertEqual(book.editor.title, "手動で変更")
        book.editor = base
        try review.adopt(into: book)
        XCTAssertThrowsError(try review.adopt(into: book))
        let saved = try await local.save(state, world: book.editor)
        XCTAssertNil(saved.opening)
        XCTAssertEqual(saved.world?.setting, base.setting)
        let opening = try await local.prepare(saved)
        XCTAssertTrue(opening.request().input[0].content.contains("月影市"))
    }
}
