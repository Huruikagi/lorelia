import XCTest
import SwiftUI
@testable import Lorelia

final class WikiTests: XCTestCase {
    private func sample() throws -> World {
        try parseWorld(text: """
        {"title":"王都の夜","player":"ミナ","setting":"王都","situation":"日没","pages":[
          {"title":"ミナ","category":"人物","sections":[{"heading":"来歴","body":"門番だった"}]},
          {"title":"北門","category":"場所","sections":[{"heading":"歴史","body":"建造された"}]}]}
        """)
    }

    func testLinkEditingAndReverseLookup() throws {
        var world = try sample()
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

    @MainActor func testWikiScreensLayOutAtPhoneWidth() throws {
        let book = Book()
        let world = try sample()
        book.editor = world
        let screens = [
            AnyView(WikiBrowser(book: book)),
            AnyView(WikiBrowser(book: book, archive: world)),
            AnyView(WikiEditor(book: book, page: world.pages[0]) { _ in })
        ]
        for screen in screens {
            let host = UIHostingController(rootView: screen)
            host.view.frame = CGRect(x: 0, y: 0, width: 375, height: 667)
            host.view.layoutIfNeeded()
            XCTAssertFalse(host.view.subviews.isEmpty)
        }
    }
}
