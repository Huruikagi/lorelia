import XCTest
import SwiftUI
import UIKit
import UserNotifications
@testable import Lorelia

final class GenerationTests: XCTestCase {
    func testProgressTracksRealDataAndLeavesRoomForSaving() {
        for detail: Detail in [.quick, .rich, .deep] {
            var count = PageCounter()
            count.append(#"{"pages":["#)
            var previous = count.units(for: detail)
            for i in 1...(detail.pageRange.upperBound + 2) {
                if i > 1 { count.append(",") }
                count.append(#"{"title":"門","sections":[{"body":""# + String(repeating: "夜", count: 500))
                XCTAssertEqual(count.count, i - 1)
                let partial = count.units(for: detail)
                XCTAssertGreaterThan(partial, previous)
                count.append(#""}]}"#)
                XCTAssertEqual(count.count, i)
                let units = count.units(for: detail)
                XCTAssertGreaterThan(units, partial)
                XCTAssertLessThan(units, 900)
                previous = units
            }
        }
        XCTAssertGreaterThan(Detail.quick.progressUnits(pages: 2), Detail.rich.progressUnits(pages: 2))
        XCTAssertGreaterThan(Detail.rich.progressUnits(pages: 2), Detail.deep.progressUnits(pages: 2))
    }

    @MainActor func testTraceDistinguishesExpiredAndCompletedWork() throws {
        var history = [GenerationTrace]()
        let lease = GenerationLifetime(title: "世界を作っています", detail: .deep, onUpdate: { history.append($0) }) {}
        lease.report("受信中", step: 10)
        lease.report("設定集が2ページできました", step: 160, pages: 2)
        lease.report("確認", step: 10)
        XCTAssertEqual(lease.units, 160)
        lease.expire(reason: "短時間の実行枠が期限切れ")
        lease.finish(success: true)
        XCTAssertEqual(lease.units, 160)
        let trace = try XCTUnwrap(history.last)
        XCTAssertEqual(trace.pages, 2)
        XCTAssertNotNil(trace.lastProgress)
        XCTAssertEqual(trace.result, "短時間の実行枠が期限切れ")
        XCTAssertEqual(trace.estimate, "とことん　目安 8〜12ページ")
        let new = GenerationLifetime(title: "世界を作っています") {}
        XCTAssertEqual(new.units, 0)
        new.report("保存中", step: 970)
        XCTAssertLessThan(new.units, 1000)
        new.finish(success: true)
        XCTAssertEqual(new.units, 1000)
    }

    @MainActor func testOutgoingRowAndRetryInput() async throws {
        let book = Book()
        let input = "  北門を開ける。\n「どうぞ」 "
        book.draft = input
        for kind: GenerationKind in [.opening, .rewrite, .suggestions, .world, .revision, .page] {
            book.beginInput(kind)
            XCTAssertNil(book.outgoing)
            XCTAssertEqual(book.draft, input)
        }
        book.beginInput(.turn)
        XCTAssertTrue(book.draft.isEmpty)
        XCTAssertEqual(book.outgoing, input)
        book.pending = "応答の途中"
        book.endInput(committed: false)
        XCTAssertNil(book.outgoing)
        XCTAssertTrue(book.pending.isEmpty)
        XCTAssertEqual(book.draft, input)
        book.run("物語を生成中", generation: .turn) { XCTFail("Cancelled before work") }
        XCTAssertEqual(book.outgoing, input)
        book.stop()
        for _ in 0..<100 where book.busy { try await Task.sleep(for: .milliseconds(5)) }
        XCTAssertFalse(book.busy)
        XCTAssertEqual(book.draft, input)
        XCTAssertNil(book.outgoing)
        book.beginInput(.turn)
        book.endInput(committed: true)
        XCTAssertNil(book.outgoing)
        XCTAssertTrue(book.draft.isEmpty)
    }

    @MainActor func testInsertingQuotesAtCursorAndAroundSelection() {
        let start = "🌙夜だ。"
        let (words, caret) = PerformanceCue.speech.inserting(in: start, at: NSRange(location: 2, length: 0))
        XCTAssertEqual(words, "🌙「」夜だ。")
        XCTAssertEqual(caret, NSRange(location: 3, length: 0))
        let (thought, selection) = PerformanceCue.thought.inserting(in: start, at: NSRange(location: 2, length: 2))
        XCTAssertEqual(thought, "🌙（夜だ）。")
        XCTAssertEqual(selection, NSRange(location: 3, length: 2))
        let (end, _) = PerformanceCue.speech.inserting(in: "返事", at: NSRange(location: 90, length: 0))
        XCTAssertEqual(end, "返事「」")
    }

    @MainActor func testCursorMovesBetweenComposerAndPerformanceSheet() {
        let cursor = DraftCursor()
        let composer = UITextView()
        var text = "🌙夜だ。"
        composer.text = text
        composer.selectedRange = NSRange(location: 2, length: 0)
        cursor.remember(composer)
        let editor = UITextView()
        editor.text = text
        cursor.editor = editor
        cursor.insert(.thought, draft: Binding(get: { text }, set: { text = $0 }))
        XCTAssertEqual(text, "🌙（）夜だ。")
        XCTAssertEqual(editor.selectedRange, NSRange(location: 3, length: 0))
        XCTAssertEqual(cursor.selection(in: text), editor.selectedRange)
        XCTAssertEqual(cursor.selection(in: "新規"), NSRange(location: 2, length: 0))
    }

    @MainActor func testNarrationPersistsPerAccountAndCanBeCleared() throws {
        let suite = "narration-" + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let book = Book(defaults: defaults)
        book.local = LocalStory(subject: "first")
        let initial = Narration(length: .brisk, style: "")
        XCTAssertEqual(book.narration, initial)
        let preference = Narration(length: .immersive, style: "目線の変化で語る")
        try book.saveNarration(preference)
        let reopened = Book(defaults: defaults)
        reopened.local = LocalStory(subject: "second")
        XCTAssertEqual(reopened.narration, initial)
        reopened.local = LocalStory(subject: "first")
        XCTAssertEqual(reopened.narration, preference)
        reopened.direction = "今回は短く"
        reopened.beginInput(.turn)
        reopened.endInput(committed: true)
        XCTAssertEqual(reopened.narration, preference)
        XCTAssertThrowsError(try reopened.saveNarration(Narration(length: .brisk, style: String(repeating: "夜", count: 1001))))
        XCTAssertEqual(reopened.narration, preference)
        try reopened.saveNarration(Narration(length: .balanced, style: "　\n "))
        XCTAssertEqual(book.narration, Narration(length: .balanced, style: ""))
        try reopened.saveNarration(initial)
        XCTAssertEqual(book.narration, initial)
    }

    @MainActor func testPerformanceAndDirectionHaveDifferentLifetimes() {
        let book = Book()
        XCTAssertTrue(PerformanceCue.valid("従来の自由入力"))
        XCTAssertFalse(PerformanceCue.valid("【台詞】\n【行動】　【心の声】"))
        XCTAssertFalse(PerformanceCue.valid("「」\n（　）"))
        XCTAssertTrue(PerformanceCue.valid("（黙っていよう）"))
        let draft = "「信じてるよ」\n笑う。\n（手紙のことは黙っていよう）"
        book.draft = draft
        book.direction = String(repeating: "夜", count: 501)
        XCTAssertFalse(book.validTurn)
        book.direction = "静かに"
        XCTAssertTrue(book.validTurn)
        book.beginInput(.turn)
        XCTAssertEqual(book.outgoing, draft)
        book.endInput(committed: false)
        XCTAssertEqual(book.draft, draft)
        XCTAssertEqual(book.direction, "静かに")
        book.beginInput(.turn)
        book.endInput(committed: true)
        XCTAssertFalse(book.hasDraft)
        XCTAssertEqual(book.rewriteDirection, "静かに")
        book.draft = "次の台詞"
        book.direction = "急いで"
        book.rewriteDirection = ""
        book.beginInput(.rewrite)
        book.endInput(committed: true)
        XCTAssertEqual(book.draft, "次の台詞")
        XCTAssertEqual(book.direction, "急いで")
        XCTAssertEqual(book.rewriteDirection, "")
        book.beginNewWorld()
        XCTAssertFalse(book.hasDraft)
    }

    func testOnlyClosedPagesCountAcrossDeltas() throws {
        var counter = PageCounter()
        let prefix = "~~~json\n" + #"{"setting":"pages ] }","other":{"pages":[{"title":"別","sections":[]}]},"pages":["#
        let page = #"{"title":"北門","category":"場所","sections":[{"heading":"引用","body":"a\"} ] \\ { b"},{"heading":"歴史","body":"過去"}]}"#
        for ch in prefix + String(page.dropLast()) {
            counter.append(String(ch))
            XCTAssertEqual(counter.count, 0)
        }
        counter.append("}")
        XCTAssertEqual(counter.count, 1)
        counter.append("," + page + "," + page + "]}")
        XCTAssertEqual(counter.count, 3)
        counter.append(prefix + page)
        XCTAssertEqual(counter.count, 3)
        XCTAssertEqual(PageCounter().count, 0)
    }

    func testPageCounterReadsActualStreamDeltas() throws {
        var stream = StoryStream()
        var counter = PageCounter()
        for part in [#"{"pag"#, #"es":[{"title":"人物","sections":["#, #"{"heading":"来歴"}]"#, "}", ",{}]}"] {
            let data = try JSONSerialization.data(withJSONObject: ["type":"response.output_text.delta","delta":part])
            let delta = try stream.consume(String(decoding: data, as: UTF8.self), seconds: 1)
            XCTAssertEqual(delta, part)
            counter.append(try XCTUnwrap(delta))
        }
        XCTAssertEqual(counter.count, 1)
        XCTAssertFalse(stream.completed)
    }

    func testOnlySavedNewWorldInBackgroundCanNotify() throws {
        let id = UUID().uuidString.lowercased()
        for kind: GenerationKind in [.turn, .opening, .rewrite, .suggestions, .page, .revision] {
            XCTAssertNil(WorldNotice.request(kind: kind, savedID: id, background: true, status: .authorized))
        }
        XCTAssertNil(WorldNotice.request(kind: .world, savedID: id, background: false, status: .authorized))
        XCTAssertNil(WorldNotice.request(kind: .world, savedID: nil, background: true, status: .authorized))
        XCTAssertNil(WorldNotice.request(kind: .world, savedID: id, background: true, status: .denied))
        XCTAssertNil(WorldNotice.request(kind: .world, savedID: id, background: true, status: .notDetermined))
        let notice = try XCTUnwrap(WorldNotice.request(kind: .world, savedID: id, background: true, status: .authorized))
        XCTAssertEqual(WorldNotice.destination(notice.identifier), id)
        XCTAssertNil(WorldNotice.destination("invalid"))
        XCTAssertNil(notice.trigger)
        XCTAssertTrue(notice.content.userInfo.isEmpty)
        XCTAssertEqual(WorldNotice.request(kind: .world, savedID: id, background: true, status: .authorized)?.identifier,
                       notice.identifier)
    }

    @MainActor func testExpirationAndCompletionAreExclusive() {
        var stops = 0
        let lease = GenerationLifetime(title: "テスト") { stops += 1 }
        lease.expire()
        lease.expire()
        lease.finish(success: true)
        XCTAssertEqual(stops, 1)
        XCTAssertTrue(lease.expired)
        let completed = GenerationLifetime(title: "テスト") { stops += 1 }
        completed.finish(success: true)
        completed.expire()
        XCTAssertEqual(stops, 1)
        XCTAssertFalse(completed.expired)
        let book = Book()
        book.buildingWorld = true
        book.stage = "世界を作っています"
        XCTAssertEqual(book.progressTitle, "世界を作っています")
        book.pageCount = 2
        XCTAssertEqual(book.progressTitle, "設定集が2ページできました")
        book.buildingWorld = false
        XCTAssertEqual(book.progressTitle, book.stage)
    }

    func testRecoveryIsAccountAndRevisionScoped() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let db = LocalStory(subject: "one", root: root)
        let state = try await db.load()
        let draft = InterruptedGeneration(revision: state.revision, kind: .world, text: "北門の夜", detail: .deep, eraMode: .named)
        try await db.remember(draft)
        let other = LocalStory(subject: "two", root: root)
        let absent = await other.interrupted(state)
        XCTAssertNil(absent)
        let reopened = LocalStory(subject: "one", root: root)
        let retry = await reopened.interrupted(state)
        XCTAssertEqual(retry?.text, "北門の夜")
        XCTAssertEqual(retry?.detail, .deep)
        XCTAssertEqual(retry?.eraMode, .named)
        let second = await reopened.interrupted(state)
        XCTAssertNil(second)
        try await db.remember(InterruptedGeneration(revision: state.revision, kind: .rewrite, text: "【心の声】秘密だ",
                                                    detail: .rich, direction: "次の演出", rewriteDirection: "前の演出"))
        let retryTurn = await reopened.interrupted(state)
        XCTAssertEqual(retryTurn?.text, "【心の声】秘密だ")
        XCTAssertEqual(retryTurn?.direction, "次の演出")
        XCTAssertEqual(retryTurn?.rewriteDirection, "前の演出")
        try await db.remember(draft)
        let world = try parseWorld(text: #"{"title":"王都","setting":"門","player":"ユキ","situation":"夜","pages":[{"title":"ユキ","category":"人物","sections":[{"heading":"来歴","body":"門番"}]}]}"#)
        let saved = try await db.apply(.create(world), to: state)
        let obsolete = await reopened.interrupted(saved)
        XCTAssertNil(obsolete)
    }

    func testAppDeclaresContinuedProcessing() throws {
        let bundle = Bundle.main
        let allowed = try XCTUnwrap(bundle.object(forInfoDictionaryKey: "BGTaskSchedulerPermittedIdentifiers") as? [String])
        XCTAssertTrue(allowed.contains((bundle.bundleIdentifier ?? "") + ".generation.*"))
        let modes = try XCTUnwrap(bundle.object(forInfoDictionaryKey: "UIBackgroundModes") as? [String])
        XCTAssertEqual(modes, ["processing"])
    }
}
