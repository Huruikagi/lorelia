import XCTest
@testable import Lorelia

final class SceneGenerationTests: XCTestCase {
    @MainActor func testConditionCarriesOnlyTheProposedChangesIntoTheSameScene() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let local = LocalStory(subject: "conditions", root: root)
        let start = try await StoryFixtures.inventory(local)
        let player = try XCTUnwrap(start.world?.player)
        let rows = try await local.attributes(start, through: start.turnCount)
        let wallet = try XCTUnwrap(rows.first(where: \.isWallet))
        let setup = try await local.prepare(start, text: "宿に泊まる")
        let agreed = try await local.finish(setup, stream: StoryStream(text: """
        宿に着いた。
        【記録】
        {"at":"0042-04-01 09:00","summary":"宿","entries":[],"rules":[],"conditions":{"edits":[
          {"op":"watch","key":"low_funds","event":"宿の主人が仕事を紹介する","all":[
             {"kind":"amount","page":"\(player)","item":"旅費","cmp":"lte","value":40}]}]}}
        """, completed: true))
        let suggestions = try await local.suggestions(agreed)
        XCTAssertFalse(suggestions.input.contains { $0.content.contains("low_funds") })
        let turn = try await local.prepare(agreed, text: "宿代を払う")
        let direction = SceneDirection(acting: .playerOnly, mismatch: .ask,
                                       narration: Narration(length: .brisk, style: ""), instruction: "")
        let scene = SceneGeneration(book: Book(), local: local, turn: turn, direction: direction)
        let payment = """
        {"op":"pay","from":"\(wallet.id)","amount":30,"note":"宿代","evidence":"宿代を払った"}
        """
        var calls = 0
        let outcome = try await scene.run { request in
            calls += 1
            if calls == 1 {
                XCTAssertFalse(request.input.contains { $0.content.contains("仕事を紹介する") })
                return StoryStream(text: """
                宿代を払った。
                【記録】
                {"at":"0042-04-01 09:10","summary":"支払済み","entries":[],"rules":[],"attributes":[\(payment)]}
                """, completed: true)
            }
            let hint = try XCTUnwrap(request.input.last?.content)
            XCTAssertTrue(hint.contains("仕事を紹介する"))
            XCTAssertTrue(hint.contains(payment))
            return StoryStream(text: """
            宿代を払った。宿の主人が仕事を紹介した。
            【記録】
            {"at":"0042-04-01 09:10","summary":"仕事の紹介","entries":[],"rules":[],"attributes":[\(payment)],
             "conditions":{"fired":[{"key":"low_funds","evidence":"仕事を紹介した"}]}}
            """, completed: true)
        }
        guard case .saved(let saved) = outcome else { return XCTFail("Expected a saved scene") }
        XCTAssertEqual(calls, 2)
        XCTAssertEqual(saved.turnCount, agreed.turnCount + 1)
        XCTAssertTrue(saved.messages.last?.content.contains("仕事を紹介した") == true)
        let history = try await local.walletHistory(saved, wallet: wallet.id, through: saved.turnCount)
        XCTAssertEqual(history.map(\.balance), [40, 70, 100])
    }

    @MainActor func testRoomChargeInterruptsSkipWithoutCommittingFutureScene() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let local = LocalStory(subject: "rent", root: root)
        let start = try await StoryFixtures.inventory(local)
        let player = try XCTUnwrap(start.world?.player)
        let contract = try await local.prepare(start, text: "毎朝30Gで泊まる")
        let agreed = try await local.finish(contract, stream: StoryStream(text: """
        宿の主人と契約した。
        【記録】
        {"at":"0042-04-01 09:00","summary":"長期滞在","entries":[],"rules":[],"recurring":[
          {"op":"schedule","page":"\(player)","public":true,"name":"宿代","next":"0042-04-02 07:00","every":1,"unit":"day","action":{"kind":"add","item":"旅費","delta":-30}}]}
        """, completed: true))
        let turn = try await local.prepare(agreed, text: "【42年4月8日 7:00まで】研究する")
        let direction = SceneDirection(acting: .playerOnly, mismatch: .ask,
                                       narration: Narration(length: .brisk, style: ""), instruction: "")
        let scene = SceneGeneration(book: Book(), local: local, turn: turn, direction: direction)
        var calls = 0
        let outcome = try await scene.run { request in
            calls += 1
            if calls == 1 {
                return StoryStream(text: """
                一週間が過ぎた。
                【記録】
                {"at":"0042-04-08 07:00","summary":"研究終了","entries":[],"rules":[]}
                """, completed: true)
            }
            XCTAssertTrue(request.input.last?.content.contains("0042-04-04 07:00") == true)
            XCTAssertFalse(request.input.last?.content.contains("研究終了") == true)
            return StoryStream(text: """
            宿の主人が扉を叩いた。
            【記録】
            {"at":"0042-04-04 07:00","summary":"宿代が足りない。","entries":[],"rules":[],"pause":"扉を叩いた"}
            """, completed: true)
        }
        guard case .saved(let saved) = outcome else { return XCTFail("Expected interrupt") }
        XCTAssertEqual(calls, 2)
        XCTAssertEqual(saved.turnCount, agreed.turnCount + 1)
        let rows = try await local.attributes(saved, through: saved.turnCount)
        XCTAssertEqual(rows.first?.value.formatted, "10 G")
        let records = try await local.schedules(saved, through: saved.turnCount)
        XCTAssertEqual(records.upcoming.first?.next, "0042-04-05 07:00")
        XCTAssertTrue(records.results.first?.contains("未払い") == true)
    }

    private let lookup = #"【検索】["鐘"]"#
    private let dice = #"【ダイス】{"reason":"足音の大きさ","dice":"1d6","outcomes":[{"max":2,"result":"微か"},{"max":6,"result":"大きい"}]}"#
    private let missed = """
    日が暮れた。
    【記録】
    {"at":"0042-03-31 19:00","summary":"宿","entries":[],"rules":[]}
    """
    private let arrival = """
    仲間の足音がした。
    【記録】
    {"at":"0042-03-31 19:30","summary":"宿","entries":[],"rules":[],"pause":"仲間の足音がした"}
    """

    // Only the transport is scripted. The pending turn, lookup, validation and
    // commit go through the same Rust store as a live scene.
    @MainActor private func scenario(_ check: @MainActor (SceneGeneration, StorySnapshot) async throws -> Void) async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let local = LocalStory(subject: "scene", root: root)
        let state = try await StoryFixtures.longStory(local, turns: 1)
        let turn = try await local.prepare(state, text: "【仲間が帰るまで】宿で待つ")
        let direction = SceneDirection(acting: .playerOnly, mismatch: .ask,
                                       narration: Narration(length: .brisk, style: "台詞中心"), instruction: "雨の音を描く")
        let scene = SceneGeneration(book: Book(), local: local, turn: turn, direction: direction)
        #if LORELIA_DEBRIEF
        var tracked = scene
        tracked.review = GenerationReview(mode: .manual, turn: 2, model: "test", rewrite: false, epoch: UUID())
        try await check(tracked, state)
        #else
        try await check(scene, state)
        #endif
    }

    @MainActor func testTimeCorrectionReplacesRejectedTextAndCommitsOnlyOnce() async throws {
        try await scenario { scene, state in
            var requests: [Generation] = []
            let outcome = try await scene.run { request in
                requests.append(request)
                if requests.count == 1 {
                    scene.book.pending = "日が暮れた。"
                    scene.book.metrics = "first"
                    return StoryStream(text: missed, completed: true)
                }
                XCTAssertTrue(scene.book.pending.isEmpty)
                scene.book.metrics = "second"
                return StoryStream(text: arrival, completed: true)
            }
            guard case .saved(let saved) = outcome else { return XCTFail("Expected a saved scene") }
            XCTAssertEqual(requests.count, 2)
            XCTAssertEqual(requests.first?.input, requests.last?.input)
            XCTAssertTrue(requests.last?.instructions.contains("検索せず") == true)
            XCTAssertEqual(saved.turnCount, state.turnCount + 1)
            XCTAssertEqual(saved.messages.last?.content, "仲間の足音がした。")
            XCTAssertEqual(saved.world?.timeline.at, "0042-03-31 19:30")
            XCTAssertEqual(scene.book.metrics, "初回の応答\nfirst\n\n時間を確認した応答\nsecond")
            #if LORELIA_DEBRIEF
            XCTAssertEqual(scene.review?.row.checks, [.timelineMismatch, .saved])
            XCTAssertEqual(scene.review?.row.retried, true)
            #endif
        }
    }

    @MainActor func testSearchThenDiceCommitsOneLocalResult() async throws {
        try await scenario { scene, state in
            var requests: [Generation] = []
            var replies = [lookup, dice, arrival]
            let outcome = try await scene.run { request in
                requests.append(request)
                let text = try XCTUnwrap(replies.first)
                replies.removeFirst()
                return StoryStream(text: text, completed: true)
            }
            guard case .saved(let saved) = outcome else { return XCTFail() }
            XCTAssertEqual(requests.count, 3)
            let final = try XCTUnwrap(requests.last)
            XCTAssertTrue(final.input[0].content.contains("追加検索"))
            XCTAssertFalse(final.instructions.contains("【ダイス】"))
            let record = try await scene.local.archive(saved, turn: state.turnCount + 1)
            let roll = try XCTUnwrap(record.roll)
            XCTAssertTrue((1...6).contains(roll.value))
            XCTAssertTrue(final.input.last?.content.contains(roll.result) == true)
            XCTAssertFalse(saved.messages.last!.content.contains("【ダイス】"))
            let links = try await scene.local.termLinks(saved, terms: false)
            XCTAssertEqual(links.rolls[saved.turnCount], roll)
            #if LORELIA_DEBRIEF
            XCTAssertEqual(scene.review?.row.storyUsage.count, 3)
            #endif
        }
    }

    @MainActor func testNamedTablePersistsAndOnlyItsIndexIsSentOnReturn() async throws {
        try await scenario { scene, _ in
            let named = dice.replacingOccurrences(of: #""dice":"#, with: #""table":"宿の足音","usage":"宿の廊下に人が来た時","dice":"#)
            var responses = [named, arrival]
            let outcome = try await scene.run { _ in
                let text = try XCTUnwrap(responses.first)
                responses.removeFirst()
                return StoryStream(text: text, completed: true)
            }
            guard case .saved(let saved) = outcome else { return XCTFail() }
            let frame = try await scene.local.archive(saved, turn: saved.turnCount)
            XCTAssertEqual(frame.roll?.table?.created, true)
            let next = try await scene.local.prepare(saved, text: "宿の廊下で耳を澄ます。")
            try await scene.local.prepareTables(next)
            let request = next.chanceRequest(request: next.request(), chance: .standard)
            XCTAssertTrue(request.input[0].content.contains("宿の廊下に人が来た時"))
            XCTAssertFalse(request.input[0].content.contains("微か"))
            let final = try next.rollDice(request: request, response: #"【ダイス】{"table":"宿の足音","reason":"廊下から聞こえる音"}"#)
            XCTAssertTrue(final.input.last?.content.contains("宿の足音") == true)
            XCTAssertFalse(final.input.last?.content.contains("outcomes") == true)
        }
    }

    @MainActor func testNoExtraRequestsWhenOffAndNoOrphanedRolls() async throws {
        for mode in ["off", "clarify", "again", "cancel", "network"] {
            try await scenario { scene, state in
                if mode == "off" { scene.book.vault.chancePreference = "off" }
                var count = 0
                do {
                    let outcome = try await scene.run { request in
                        count += 1
                        if mode == "off" { XCTAssertFalse(request.instructions.contains("【ダイス】")) }
                        if count == 2 && mode == "cancel" { throw CancellationError() }
                        if count == 2 && mode == "network" { throw URLError(.timedOut) }
                        return StoryStream(text: count == 2 && mode == "clarify" ? "【確認】待ちますか？" : dice, completed: true)
                    }
                    guard case .clarification = outcome, mode == "clarify" else { return XCTFail() }
                } catch is Failure where mode == "off" {
                } catch StoryError.InvalidRecord where mode == "again" {
                } catch is CancellationError where mode == "cancel" {
                } catch is URLError where mode == "network" {}
                XCTAssertEqual(count, mode == "off" ? 1 : 2)
                let current = try await scene.local.load()
                XCTAssertEqual(current, state)
            }
        }
    }

    @MainActor func testSearchUsesTheOnlyFollowUpEvenIfTimeIsWrong() async throws {
        try await scenario { scene, state in
            var requests: [Generation] = []
            do {
                _ = try await scene.run { request in
                    requests.append(request)
                    return StoryStream(text: requests.count == 1 ? lookup : missed, completed: true)
                }
                XCTFail("Expected a timeline mismatch")
            } catch StoryError.TimelineMismatch {}
            XCTAssertEqual(requests.count, 2)
            let followUp = try XCTUnwrap(requests.last)
            XCTAssertTrue(followUp.input[0].content.contains("追加検索"))
            XCTAssertEqual(followUp.input.filter { $0.content.contains("雨の音を描く") }.count, 1)
            let unchanged = try await scene.local.load()
            XCTAssertEqual(unchanged.revision, state.revision)
            #if LORELIA_DEBRIEF
            XCTAssertEqual(scene.review?.row.checks, [.timelineMismatch])
            XCTAssertEqual(scene.review?.row.searched, true)
            XCTAssertEqual(scene.review?.row.retried, false)
            #endif
        }
    }

    @MainActor func testClarificationNeverCommitsAfterEitherFollowUpOrFirstAttempt() async throws {
        for prefix in [[], [lookup], [missed]] {
            try await scenario { scene, state in
                var replies = prefix + ["【確認】宿で待ちますか？"]
                let outcome = try await scene.run { _ in
                    let text = try XCTUnwrap(replies.first)
                    replies.removeFirst()
                    return StoryStream(text: text, completed: true)
                }
                guard case .clarification(let question) = outcome else { return XCTFail("Unexpected save") }
                XCTAssertEqual(question, "宿で待ちますか？")
                XCTAssertTrue(replies.isEmpty)
                let unchanged = try await scene.local.load()
                XCTAssertEqual(unchanged.revision, state.revision)
                #if LORELIA_DEBRIEF
                XCTAssertEqual(scene.review?.row.checks.last, .clarification)
                #endif
            }
        }
    }
}
