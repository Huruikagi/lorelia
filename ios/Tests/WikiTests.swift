import XCTest
@testable import Lorelia

final class WikiTests: XCTestCase {
    func testLinkEditingAndReverseLookup() throws {
        var world = try StoryFixtures.sample()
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
        let world = try StoryFixtures.sample()
        var section = WikiSection(heading: "記録", body: "ミナは北門の門番だった。", links: [])
        for page in world.pages { section.connect(label: page.title, to: page) }
        XCTAssertEqual(section.body, "[[ミナ]]は[[北門]]の門番だった。")
    }

    func testAutomaticRecordSurvivesReloadAndRewindsForRetry() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let db = LocalStory(subject: "clock", root: root)
        let initial = try await db.load()
        let draft = try await db.save(initial, world: StoryFixtures.sample())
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

    func testTermLinksRespectOverlapsAmbiguityAndOriginalText() throws {
        let world = try StoryFixtures.sample()
        var guardPage = world.pages[1]
        guardPage.id = UUID().uuidString
        guardPage.title = "北門警備隊"
        let text = "🌙北門警備隊と北門警備隊。北門とミナ、北門。"
        let linked = TranscriptLinks.annotate(text, pages: world.pages + [guardPage, world.pages[0]], turn: 4)
        XCTAssertEqual(String(linked.characters), text)
        XCTAssertEqual(linked.runs.compactMap { $0.link?.path }, ["/4/" + guardPage.id, "/4/" + world.pages[1].id])
    }
}
