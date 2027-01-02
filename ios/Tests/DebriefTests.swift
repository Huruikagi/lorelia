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

    @MainActor func testLegacyAccountKeepsSceneOnlyAndOldRowsExportWithTarget() throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set("always", forKey: "lorelia.debrief.mode.old")
        let center = DebriefCenter(account: "old", defaults: defaults)
        XCTAssertEqual(center.mode, .always)
        XCTAssertEqual(center.targets, [.scene])
        for target in DebriefTarget.allCases where target != .scene {
            XCTAssertNil(center.begin(target: target, model: "test"))
        }
        let review = try XCTUnwrap(center.begin(turn: 3, model: "test"))
        review.receive(request, StoryStream(text: "本文", completed: true))
        review.check(.saved)
        center.setTarget(.scene, enabled: false)
        center.finish(review, session: nil)
        XCTAssertEqual(center.running, 0)
        XCTAssertTrue(DebriefCenter(account: "old", defaults: defaults).targets.isEmpty)
        center.setTarget(.page, enabled: true)
        XCTAssertEqual(DebriefCenter(account: "old", defaults: defaults).targets, [.page])
        XCTAssertEqual(DebriefCenter(account: "another", defaults: defaults).targets, [.scene])
        center.setMode(.off)
        XCTAssertNil(center.begin(target: .page, model: "test"))

        var old = review.row
        old.target = nil
        let bytes = try JSONEncoder().encode(old)
        XCTAssertFalse(String(decoding: bytes, as: UTF8.self).contains(#""target""#))
        let decoded = try JSONDecoder().decode(DebriefRecord.self, from: bytes)
        XCTAssertEqual(decoded.title, "本編・ターン3")
        XCTAssertTrue(try DebriefRecord.jsonLines([decoded]).contains(#""target":"scene""#))
    }

    @MainActor func testEachOperationReviewsOnlyRejectedResultsInAnomalyMode() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { try? FileManager.default.removeItem(at: root); defaults.removePersistentDomain(forName: suite) }
        let fake = FakeReview()
        let center = DebriefCenter(account: LocalStory(subject: "one").accountKey, defaults: defaults, root: root) { _, _, data in
            try await fake.respond(data, answer: #"{"findings":[]}"#)
        }
        let cases: [(GenerationKind, ExpansionMode?, DebriefTarget, GenerationCheck, GenerationCheck)] = [
            (.world, nil, .world, .saved, .invalidWorld),
            (.revision, nil, .revision, .preview, .invalidRevision),
            (.page, nil, .page, .preview, .invalidPage),
            (.expansion, .broaden, .broaden, .preview, .invalidExpansion),
            (.expansion, .deepen, .deepen, .preview, .invalidExpansion),
            (.suggestions, nil, .suggestions, .suggested, .invalidSuggestions),
            (.interlude, nil, .interlude, .saved, .invalidInterlude)
        ]
        XCTAssertEqual(DebriefTarget(kind: .expansion, expansion: .focus(id: "page-id")), .deepen)
        XCTAssertNil(DebriefTarget(kind: .expansion))
        center.setMode(.anomalies)
        for (kind, expansion, target, success, failure) in cases {
            XCTAssertEqual(DebriefTarget(kind: kind, expansion: expansion), target)
            center.setTarget(target, enabled: true)
            let stream = StoryStream(text: "応答の原文", completed: true)
            let ok = try XCTUnwrap(center.begin(target: target, model: "test"))
            let value = try await ok.resolve(request, stream) { _ in 42 }
            XCTAssertEqual(value, 42)
            XCTAssertEqual(ok.row.checks, [success])
            XCTAssertFalse(ok.row.anomaly)
            center.finish(ok, session: session)
            XCTAssertEqual(center.running, 0)
            let rejected = try XCTUnwrap(center.begin(target: target, model: "test"))
            do {
                try await rejected.resolve(request, stream) { response -> Void in
                    switch target {
                    case .interlude: throw StoryError.InvalidRecord
                    case .suggestions: _ = try parseSuggestions(text: response.text)
                    default: throw Failure("形式不正")
                    }
                }
                XCTFail("Validation must still fail")
            } catch {
                XCTAssertEqual(rejected.row.checks, [failure])
                XCTAssertTrue(rejected.row.anomaly)
            }
            center.finish(rejected, session: session)
            center.finish(rejected, session: session)
            try await waitFor { center.running == 0 }
            let last = await fake.last
            XCTAssertTrue(last.contains(target.rawValue) && last.contains(failure.rawValue))
            XCTAssertTrue(Finding.guide(for: target).contains(target.focus))
        }
        try await waitFor { center.rows.count == cases.count * 2 }
        let calls = await fake.calls
        XCTAssertEqual(calls, cases.count)
        XCTAssertEqual(center.rows.filter { $0.status == .clean }.count, cases.count)
        let export = try DebriefRecord.jsonLines(center.rows)
        for raw in ["応答の原文", "形式不正", "秘密", "非公開", #""turn":"#] {
            XCTAssertFalse(export.contains(raw))
        }
    }

    @MainActor func testSlowReviewDoesNotBlockPreviewAdoptionOrNextOperation() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { try? FileManager.default.removeItem(at: root); defaults.removePersistentDomain(forName: suite) }
        let local = LocalStory(subject: "one", root: root)
        let state = try await StoryFixtures.longStory(local, turns: 1)
        let book = Book(defaults: defaults)
        book.display(state)
        book.screen = .settings
        book.draft = "書きかけの台詞"
        let source = ExpansionSource(world: book.editor, story: state, mode: .broaden)
        let gate = AsyncStream<Void>.makeStream()
        defer { gate.continuation.finish() }
        let center = DebriefCenter(account: local.accountKey, defaults: defaults, root: root) { _, _, _ in
            for await _ in gate.stream {}
            throw URLError(.timedOut)
        }
        center.setTarget(.broaden, enabled: true)
        center.setMode(.always)
        let review = try XCTUnwrap(center.begin(target: .broaden, model: "test"))
        let preview = try await review.resolve(source.request(), StoryFixtures.expansion(book.editor)) {
            try source.preview($0)
        }
        center.finish(review, session: session)
        XCTAssertEqual(review.row.title, "世界を広げる")
        XCTAssertEqual(review.row.checks, [.preview])
        await Task.yield()
        XCTAssertEqual(center.running, 1)
        try preview.adopt(into: book)
        XCTAssertNotNil(center.begin(turn: 2, model: "test"))
        gate.continuation.finish()
        try await waitFor { center.running == 0 }
        XCTAssertEqual(center.rows.count, 1)
        XCTAssertEqual(center.rows.first?.status, .failed)
        XCTAssertEqual(book.editor, preview.proposal.world)
        XCTAssertEqual(book.draft, "書きかけの台詞")
    }

    @MainActor func testManualInterludeUsesOnlySubmittedReportAndSurvivesExcludedGeneration() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { try? FileManager.default.removeItem(at: root); defaults.removePersistentDomain(forName: suite) }
        let local = LocalStory(subject: "one", root: root)
        let (state, item) = try await StoryFixtures.interlude(local)
        let plan = try await local.planReading(state.revision, item)
        let fake = FakeReview()
        let center = DebriefCenter(account: local.accountKey, defaults: defaults, root: root) { _, _, data in
            try await fake.respond(data, answer: "fail")
        }
        center.setMode(.manual)
        center.setTarget(.interlude, enabled: true)
        let review = try XCTUnwrap(center.begin(target: .interlude, turn: item.turn, model: "test"))
        let response = StoryStream(text: "リゼは船員に尋ねた。", completed: true)
        let saved = try await review.resolve(plan, response) {
            try await local.finishReading(state.revision, item, stream: $0)
        }
        center.finish(review, session: session)
        XCTAssertNil(center.begin(target: .world, model: "test"))
        XCTAssertEqual(center.pending?.title, "仲間の幕間・ターン1")
        center.runManual(session: session)
        center.runManual(session: session)
        try await waitFor { center.running == 0 }
        let reread = try await local.reading(state.revision, item)
        XCTAssertEqual(reread, saved)
        XCTAssertEqual(center.rows.first?.status, .failed)
        let calls = await fake.calls
        let content = await fake.last
        XCTAssertEqual(calls, 1)
        XCTAssertTrue(content.contains("明日の朝") && content.contains(response.text))
        XCTAssertFalse(content.contains("隠し通路") || content.contains("北門"))
        XCTAssertFalse(try DebriefRecord.jsonLines(center.rows).contains("リゼ"))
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
