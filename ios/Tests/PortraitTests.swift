import XCTest
import UIKit
@testable import Lorelia

final class PortraitTests: XCTestCase {
    private func sample() throws -> World {
        try parseWorld(text: """
        {"title":"王都の夜","player":"ミナ","setting":"王都","situation":"日没","pages":[
          {"title":"ミナ","category":"人物","sections":[
            {"heading":"年齢","body":"28歳"},
            {"heading":"容姿","body":"銀髪で[[北門]]の徽章をつけている"},
            {"heading":"性別","body":"   "},
            {"heading":"来歴","body":"元密偵"},
            {"heading":"装備","body":"槍"}]}]}
        """)
    }

    func testOnlySelectedSectionsEnterPrompt() throws {
        let page = try sample().pages[0]
        let prompt = PortraitPrompt(page: page)
        XCTAssertEqual(prompt.sections.map(\.heading), ["年齢", "容姿", "来歴", "装備"])
        let text = prompt.text(including: prompt.recommended)
        XCTAssertTrue(text.contains("ミナ"))
        XCTAssertTrue(text.contains("28歳"))
        XCTAssertTrue(text.contains("銀髪で北門の徽章"))
        XCTAssertFalse(text.contains("[["))
        XCTAssertFalse(text.contains("元密偵"))
        XCTAssertFalse(text.contains("槍"))
        let custom = prompt.text(including: [3])
        XCTAssertTrue(custom.contains("槍"))
        XCTAssertFalse(custom.contains("銀髪"))
        XCTAssertTrue(prompt.text(including: []).contains("正方形"))
    }

    func testDragAndZoomAlwaysCoverCrop() {
        let wide = CGSize(width: 900, height: 300)
        let extreme = CGSize(width: 10, height: -20)
        let right = PortraitCrop().adjusted(for: wide, drag: extreme)
        XCTAssertEqual(right.frame(for: wide, side: 100), CGRect(x: 0, y: 0, width: 300, height: 100))
        let tall = CGSize(width: 300, height: 600)
        let zoomed = PortraitCrop().adjusted(for: tall, scale: 10, drag: extreme)
        XCTAssertEqual(zoomed.zoom, 8)
        XCTAssertEqual(zoomed.frame(for: tall, side: 40).maxY, 40, accuracy: 0.001)
        let reset = zoomed.adjusted(for: tall, scale: 0.01)
        XCTAssertEqual(reset.zoom, 1)
        XCTAssertEqual(reset.offset.width, 0)
    }

    @MainActor func testCropFileAndReopenStory() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let file = root.appending(path: "portrait.png")
        let input = try XCTUnwrap(avatarPng(parts: avatarPresets()[1], size: 320))
        try input.write(to: file)
        XCTAssertThrowsError(try PortraitInput.decode(Data("invalid".utf8)))
        let image = try PortraitInput.fromFile(file)
        let crop = PortraitCrop().adjusted(for: image.size, scale: 1.25)
        let data = try XCTUnwrap(crop.png(image))
        XCTAssertEqual(UIImage(data: data)?.size, CGSize(width: 512, height: 512))

        var world = try sample()
        let id = UUID().uuidString
        world.pages[0].photo = id
        let local = LocalStory(subject: "photo", root: root)
        let empty = try await local.load()
        _ = try await local.save(empty, world: world, photos: [id: data])
        let reopened = LocalStory(subject: "photo", root: root)
        let saved = try await reopened.load()
        let bytes = try await reopened.photo(id)
        XCTAssertEqual(bytes, data)
        let cast = SceneCast(try XCTUnwrap(saved.world))
        XCTAssertEqual(cast.player?.photo, id)
        XCTAssertEqual(cast.blocks(AttributedString("ミナ「行こう」")).first?.speaker?.photo, id)
    }
}
