import XCTest
@testable import Lorelia

extension StoryFixtures {
    static func inventory(_ local: LocalStory) async throws -> StorySnapshot {
        let world = try parseWorld(text: """
        {"title":"旅立ちの日","player":"ミナ","setting":"王都","situation":"夜","pages":[
         {"title":"ミナ","category":"人物","sections":[{"heading":"来歴","body":"行商人"}]},
         {"title":"リゼ","category":"人物","sections":[{"heading":"来歴","body":"幼なじみ"}]},
         {"title":"赤い宝石のペンダント","category":"道具","sections":[{"heading":"由来","body":"母が旅先で見つけた宝石。"}]}]}
        """)
        let empty = try await local.load()
        let draft = try await local.save(empty, world: world)
        let opening = try await local.prepare(draft)
        let first = try await local.finish(opening, stream: StoryStream(text: """
        母「このペンダントを持ってお行き」
        赤い宝石を首にかけ、机の上の髪飾りを手に取った。
        【記録】
        {"at":"0042-03-31 20:30","summary":"出発前夜","entries":[],"rules":[],
        "attributes":[{"op":"create","page":"\(world.player)","name":"旅費","public":true,"value":{"kind":"money","amount":100,"currency":"G"}}],
        "inventory":[
        {"op":"slots","labels":["右手","左手","身体","首"]},
        {"op":"gain","owner":"@player","name":"赤い宝石のペンダント","qty":1,"slot":"首","note":"母から譲り受けた","public":true,"evidence":"赤い宝石を首にかけ"},
        {"op":"gain","owner":"@player","name":"髪飾り","qty":1,"note":"出発前夜に机から取り上げた","public":true,"evidence":"髪飾りを手に取った"},
        {"op":"gain","owner":"\(world.pages[1].id)","name":"密書","qty":1,"public":false,"note":"城で受け取った"}]}
        """, completed: true))
        let pack = try await local.inventory(first)
        let hairpin = try XCTUnwrap(pack.items.first { $0.name == "髪飾り" })
        let second = try await local.prepare(first, text: "リゼに髪飾りを渡し、薬を買う。")
        return try await local.finish(second, stream: StoryStream(text: """
        リゼは髪飾りを受け取り、そっと髪に挿した。
        道具屋で回復薬を三本買い、古びた鍵を店先で拾った。
        【記録】
        {"at":"0042-04-01 08:00","summary":"旅立ちの朝","entries":[],"rules":[],
        "inventory":[
        {"op":"give","id":"\(hairpin.id)","owner":"\(world.pages[1].id)","public":true,"note":"旅立ちの朝にリゼに贈った","evidence":"リゼは髪飾りを受け取り"},
        {"op":"wear","id":"\(hairpin.id)","slot":"髪","public":true,"note":"リゼが髪に挿した","evidence":"髪に挿した"},
        {"op":"gain","owner":"@player","qty":3,"name":"回復薬","price":10,"public":true,"note":"王都の道具屋で購入","evidence":"回復薬を三本買い"},
        {"op":"gain","owner":"@player","qty":1,"name":"古びた鍵","public":true,"note":"道具屋の店先で拾った","evidence":"古びた鍵を店先で拾った"}]}
        """, completed: true))
    }
}

final class InventoryTests: XCTestCase {
    @MainActor func testGiftAndCorrectedPlacement() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let local = LocalStory(subject: "items", root: root)
        let story = try await StoryFixtures.inventory(local)
        let bag = try await local.inventory(story)
        XCTAssertEqual(bag.items.count, 4)
        XCTAssertEqual(bag.items.first?.tool, story.world?.pages.last?.id)
        let gift = try XCTUnwrap(bag.items.first { $0.name == "髪飾り" })
        XCTAssertEqual(gift.location, "髪に装備中")
        XCTAssertEqual(gift.origin, "旅立ちの朝にリゼに贈った")
        XCTAssertNotEqual(gift.owner, story.world?.player)
        let memories = try await local.itemMemories(story, id: gift.id, through: 1)
        XCTAssertEqual(memories.map(\.turn), [1, 0])
        let cash = try await local.attributes(story, through: 1)
        XCTAssertEqual(cash.first?.value.formatted, "70 G")
        let wallet = try XCTUnwrap(cash.first)
        XCTAssertTrue(wallet.isWallet)
        let history = try await local.walletHistory(story, wallet: wallet.id, through: 1)
        XCTAssertEqual(history.map(\.balance), [70, 100])
        XCTAssertEqual(history.first?.note, "回復薬 × 3")
        var key = try XCTUnwrap(bag.items.first { $0.name == "古びた鍵" })
        key.place = "宿の引き出し"
        let saved = try await local.correct(story, item: key)
        let old = try await local.inventory(saved, through: 1)
        XCTAssertEqual(old.items.first { $0.id == key.id }?.location, "携帯中")
        let suggestion = try await local.suggestions(saved)
        XCTAssertTrue(suggestion.input[0].content.contains(key.place))
        XCTAssertFalse(suggestion.input[0].content.contains("密書"))
    }
}
