import XCTest
import UserNotifications
@testable import Lorelia

final class GenerationTests: XCTestCase {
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
        let draft = InterruptedGeneration(revision: state.revision, kind: .world, text: "北門の夜", detail: .deep)
        try await db.remember(draft)
        let other = LocalStory(subject: "two", root: root)
        let absent = await other.interrupted(state)
        XCTAssertNil(absent)
        let reopened = LocalStory(subject: "one", root: root)
        let retry = await reopened.interrupted(state)
        XCTAssertEqual(retry?.text, "北門の夜")
        XCTAssertEqual(retry?.detail, .deep)
        let second = await reopened.interrupted(state)
        XCTAssertNil(second)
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
