#if LORELIA_DEBRIEF
import XCTest
@testable import Lorelia

private actor FakeReview {
    var calls = 0
    var last = ""
    func respond(_ input: ReviewMaterial, answer: String) throws -> StoryStream {
        calls += 1
        last = try input.request().input[0].content
        if answer == "fail" { throw URLError(.timedOut) }
        return StoryStream(text: answer, completed: true, usage: TokenCounts(input: 800, output: 20))
    }
}

final class DebriefTests: XCTestCase {
    private let finding = #"{"findings":[{"category":"api_limitation","target":"search","severity":"medium","observation":"broad","impact":"unverified","suggestion":"date_filter","extra":"王都の秘密"}]}"#
    private let session = Session(account: Registration(client: "test", subject: "one", label: "private"),
                                  access: "credential", refresh: nil, expiry: .distantFuture)
    private let request = Generation(instructions: "非公開の指示", input: [StoryMessage(role: "user", content: "秘密の行動")])

    func testCodesAndSamplingBoundaries() throws {
        let result = try Finding.parse(finding)
        XCTAssertEqual(result.first?.label("target"), "検索")
        XCTAssertThrowsError(try Finding.parse(finding.replacingOccurrences(of: "broad", with: "秘密")))
        XCTAssertThrowsError(try Finding.parse("【検索】"))
        XCTAssertTrue(try Finding.parse(#"{"findings":[]}"#).isEmpty)
        XCTAssertTrue(DebriefMode.sampled.automatic(anomaly: false, roll: 14))
        XCTAssertFalse(DebriefMode.sampled.automatic(anomaly: true, roll: 15))
        XCTAssertFalse(DebriefMode.off.automatic(anomaly: true, roll: 0))
        XCTAssertFalse(DebriefMode.manual.automatic(anomaly: true, roll: 0))
        XCTAssertTrue(DebriefMode.always.automatic(anomaly: false, roll: 99))
        XCTAssertFalse(DebriefMode.anomalies.automatic(anomaly: false, roll: 0))
    }

    @MainActor private func waitFor(_ test: () -> Bool) async throws {
        for _ in 0..<200 {
            if test() { return }
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTFail("Review did not finish")
    }

    @MainActor func testOneReviewForRetryAndSearchWithoutLeakingAnyMaterial() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { try? FileManager.default.removeItem(at: root); defaults.removePersistentDomain(forName: suite) }
        let local = LocalStory(subject: "one", root: root)
        let fake = FakeReview()
        let response = finding
        let center = DebriefCenter(account: local.accountKey, defaults: defaults, root: root) { _, _, data in
            try await fake.respond(data, answer: response)
        }
        XCTAssertNil(center.begin(turn: 1, model: "model", rewrite: false))
        XCTAssertFalse(FileManager.default.fileExists(atPath: root.path))
        center.setMode(.anomalies)
        let review = try XCTUnwrap(center.begin(turn: 5, model: "model", rewrite: true))
        var stream = StoryStream(text: "未公開の本文", completed: true)
        stream.usage = TokenCounts(input: 200, output: 30)
        review.receive(request, stream)
        review.check(.timelineMismatch)
        review.retry()
        review.receive(request, StoryStream(text: "再試行後の本文", completed: true))
        review.check(.saved)
        center.finish(review, session: session)
        center.finish(review, session: session)
        try await waitFor { center.running == 0 }
        let calls = await fake.calls
        let input = await fake.last
        XCTAssertEqual(calls, 1)
        XCTAssertTrue(input.contains("再試行後の本文") && input.contains("未公開の本文") && input.contains("timelineMismatch"))
        XCTAssertFalse(input.contains("credential"))
        let row = try XCTUnwrap(center.rows.first)
        XCTAssertTrue(row.retried && row.rewrite)
        XCTAssertEqual(row.status, .findings)
        XCTAssertEqual(row.storyUsage.count, 2)
        XCTAssertEqual(row.storyUsage.first?.input, 200)
        XCTAssertEqual(row.reviewUsage.output, 20)
        let search = try XCTUnwrap(center.begin(turn: 6, model: "model", rewrite: false))
        search.receive(request, StoryStream(text: "【検索】", completed: true))
        search.search(LookupResult(request: request, sceneHits: 0, sectionHits: 0))
        search.receive(request, stream)
        search.check(.saved)
        center.finish(search, session: session)
        try await waitFor { center.running == 0 }
        let total = await fake.calls
        XCTAssertEqual(total, 2)
        let reopened = DebriefCenter(account: local.accountKey, defaults: defaults, root: root)
        await reopened.refresh()
        XCTAssertEqual(reopened.mode, .anomalies)
        let lines = try DebriefRecord.jsonLines(reopened.rows)
        XCTAssertEqual(lines.split(separator: "\n").count, 2)
        for raw in ["未公開", "秘密", "非公開", "再試行後", "credential", "private", local.accountKey] {
            XCTAssertFalse(lines.contains(raw))
        }
        let other = DebriefCenter(account: LocalStory(subject: "two").accountKey, defaults: defaults, root: root)
        await other.refresh()
        XCTAssertTrue(other.rows.isEmpty)
        XCTAssertEqual(other.mode, .off)
        await reopened.clear()
        await center.refresh()
        XCTAssertTrue(center.rows.isEmpty)
    }

    @MainActor func testManualIsOneShotAndFailuresStaySeparate() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { try? FileManager.default.removeItem(at: root); defaults.removePersistentDomain(forName: suite) }
        let fake = FakeReview()
        let center = DebriefCenter(account: LocalStory(subject: "one").accountKey, defaults: defaults, root: root) { _, model, data in
            try await fake.respond(data, answer: model == "clean" ? #"{"findings":[]}"# : model)
        }
        center.setMode(.manual)
        for (name, expected) in [("clean", DebriefStatus.clean), ("bad", .invalid), ("fail", .failed)] {
            let review = try XCTUnwrap(center.begin(turn: 1, model: name, rewrite: false))
            review.receive(request, StoryStream(text: "秘密の記録", completed: true))
            review.check(.invalidRecord)
            center.finish(review, session: session)
            try await waitFor { center.rows.first?.id == review.row.id }
            XCTAssertEqual(center.rows.first?.status, .skipped)
            center.runManual(session: session)
            center.runManual(session: session)
            try await waitFor { center.running == 0 }
            XCTAssertEqual(center.rows.first?.status, expected)
        }
        let calls = await fake.calls
        XCTAssertEqual(calls, 3)
        XCTAssertEqual(center.rows.count, 3)
        let last = try XCTUnwrap(center.begin(turn: 2, model: "clean", rewrite: false))
        last.receive(request, StoryStream(text: "本文", completed: true))
        last.check(.saved)
        center.finish(last, session: session)
        center.setMode(.off)
        XCTAssertNil(center.pending)
        await center.clear()
        await center.refresh()
        XCTAssertTrue(center.rows.isEmpty)
    }
}
#endif
