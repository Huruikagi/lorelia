import XCTest
@testable import Lorelia

extension StoryFixtures {
    static func attributes(_ local: LocalStory) async throws -> StorySnapshot {
        var world = try sample()
        world.timeline.at = "0042-03-31 18:00"
        world.pages[0].avatar = avatarPresets()[4]
        let empty = try await local.load()
        let initial = try await local.save(empty, world: world)
        let opening = try await local.prepare(initial)
        let first = try await local.finish(opening, stream: StoryStream(text: """
        ミナは北門のそばの宿に入った。
        【記録】
        {"at":"0042-03-31 18:30","summary":"宿に着いた。","entries":[],"rules":[],"attributes":[
        {"op":"create","page":"\(world.player)","name":"所持金","public":true,"value":{"kind":"money","amount":1250,"currency":"G"}},
        {"op":"create","page":"\(world.player)","name":"体力","public":true,"value":{"kind":"number","amount":8,"min":0,"max":10}},
        {"op":"create","page":"\(world.player)","name":"勤務","public":true,"value":{"kind":"state","label":"待機中","choices":["待機中","出動中"]}},
        {"op":"create","page":"@world","name":"天候","public":true,"value":{"kind":"state","label":"小雨","choices":["小雨","晴れ"]}},
        {"op":"create","page":"\(world.pages[1].id)","name":"警戒度","public":false,"value":{"kind":"number","amount":72}}]}
        """, completed: true))
        let current = try await local.attributes(first, through: 0)
        let money = try XCTUnwrap(current.first { $0.name == "所持金" })
        let second = try await local.prepare(first, text: "宿代を払う。")
        return try await local.finish(second, stream: StoryStream(text: """
        ミナは銀貨を数え、部屋の鍵を受け取った。
        【記録】
        {"at":"0042-03-31 18:40","summary":"宿代を支払った。","entries":[],"rules":[],
        "attributes":[{"op":"pay","from":"\(money.id)","amount":300,"note":"白鹿亭の宿代","evidence":"銀貨を数え"}]}
        """, completed: true))
    }
}

final class AttributeTests: XCTestCase {
    @MainActor func testPublicRowsAndArchiveCutoff() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let local = LocalStory(subject: "attributes", root: root)
        let story = try await StoryFixtures.attributes(local)
        let before = try XCTUnwrap(SharedHistory(local: local, story: story, turn: 1, before: true))
        let current = try XCTUnwrap(SharedHistory(local: local, story: story))
        XCTAssertNotEqual(before.attributeKey, current.attributeKey)
        let old = try await local.attributes(story, through: before.through)
        let rows = try await local.attributes(story, through: current.through)
        XCTAssertEqual(rows.map(\.name), ["所持金", "体力", "勤務", "天候"])
        let money = try XCTUnwrap(rows.first)
        XCTAssertEqual(money.pageId, story.world?.player)
        XCTAssertEqual(money.previous, old.first?.value)
        XCTAssertEqual(money.value.formatted, "950 G")
        let past = try await local.walletHistory(story, wallet: money.id, through: before.through)
        XCTAssertEqual(past.map(\.balance), [1250])
        let history = try await local.walletHistory(story, wallet: money.id, through: current.through)
        XCTAssertEqual(history.map(\.balance), [950, 1250])
        XCTAssertEqual(history.first?.change(in: "G"), "−300 G")
        XCTAssertTrue(history.last?.opening == true)
        XCTAssertEqual(rows.filter(\.changed).count, 1)
        XCTAssertEqual(rows[1].value.fraction, 0.8)
        XCTAssertEqual(rows[2].value.formatted, "待機中")
        XCTAssertNil(rows.last?.pageId)
        let suggestions = try await local.suggestions(story)
        XCTAssertTrue(suggestions.input.first?.content.contains("所持金") == true)
        XCTAssertFalse(suggestions.input.contains { $0.content.contains("警戒度") })
    }
}
