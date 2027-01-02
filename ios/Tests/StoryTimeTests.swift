import XCTest
@testable import Lorelia

final class StoryTimeTests: XCTestCase {
    func testInterludeIsOptionalAndOnlyCompletedTextIsCached() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let local = LocalStory(subject: "side", root: root)
        let (state, item) = try await StoryFixtures.interlude(local)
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

    func testCalendarNavigationAndAdvanceKeepTheStoryUntouched() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let local = LocalStory(subject: "calendar", root: root)
        let state = try await StoryFixtures.calendar(local)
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
        let story = try await StoryFixtures.longStory(local, turns: 1)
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
        var world = try StoryFixtures.sample()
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
}
