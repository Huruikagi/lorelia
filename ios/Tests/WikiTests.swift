import XCTest
import SwiftUI
import UIKit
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

    func testLinkingTwoNamesInOneSentence() throws {
        let world = try sample()
        var section = WikiSection(heading: "記録", body: "ミナは北門の門番だった。", links: [])
        for page in world.pages { section.connect(label: page.title, to: page) }
        XCTAssertEqual(section.body, "[[ミナ]]は[[北門]]の門番だった。")
    }

    @MainActor func testWikiScreensLayOutAtPhoneWidth() async throws {
        let book = Book()
        var world = try sample()
        var hero = world.pages[0]
        hero.sections = [
            WikiSection(heading: "基本情報", body: "王都と港町を行き来する行商人。28歳。", links: []),
            WikiSection(heading: "来歴", body: "かつて[[北門]]を守る衛兵だった。辞めた理由は同僚にも話していない。", links: []),
            WikiSection(heading: "口調", body: "困ったときほど丁寧な言葉を使う。", links: [])
        ]
        world.replacePage(hero)
        book.editor = world
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        defer { window.isHidden = true }
        let screens: [(String, AnyView)] = [
            ("index", AnyView(WikiBrowser(book: book))),
            ("archive", AnyView(WikiBrowser(book: book, archive: world))),
            ("article", AnyView(NavigationStack { WikiArticle(world: world, page: world.pages[0]) { _ in } }.tint(.pine))),
            ("editor", AnyView(WikiEditor(book: book, page: world.pages[0]) { _ in }))
        ]
        for (name, screen) in screens {
            let host = UIHostingController(rootView: screen.frame(width: 375, height: 667))
            window.rootViewController = host
            window.isHidden = false
            let view = try XCTUnwrap(host.view)
            view.layoutIfNeeded()
            await Task.yield()
            let rect = CGRect(x: view.bounds.midX - 187.5, y: view.bounds.midY - 333.5, width: 375, height: 667)
            let image = UIGraphicsImageRenderer(size: rect.size).image { context in
                context.cgContext.translateBy(x: -rect.minX, y: -rect.minY)
                view.drawHierarchy(in: view.bounds, afterScreenUpdates: true)
            }
            let data = try XCTUnwrap(image.pngData())
            try data.write(to: URL.cachesDirectory.appending(path: "wiki-\(name).png"))
            // SwiftUI may render without UIKit child views. Verify visible contrast
            // within the page body, excluding navigation chrome and the window.
            let pixels = try XCTUnwrap(CGContext(data: nil, width: 150, height: 260,
                bitsPerComponent: 8, bytesPerRow: 150, space: CGColorSpaceCreateDeviceGray(),
                bitmapInfo: CGImageAlphaInfo.none.rawValue))
            pixels.draw(try XCTUnwrap(image.cgImage), in: CGRect(x: 0, y: 0, width: 150, height: 260))
            let ptr = try XCTUnwrap(pixels.data).assumingMemoryBound(to: UInt8.self)
            let body = UnsafeBufferPointer(start: ptr.advanced(by: 150 * 40), count: 150 * 180)
            XCTAssertGreaterThan(Int(body.max() ?? 0) - Int(body.min() ?? 0), 35, "\(name) has no visible content")
        }
    }
}
