import XCTest
import SwiftUI
@testable import Lorelia

final class DisplayTests: XCTestCase {
    func testRelativeTypeScaleAndIndependentSpacing() {
        XCTAssertNil(ReadingTheme.system.scheme)
        XCTAssertEqual(ReadingTheme.dark.scheme, .dark)
        XCTAssertEqual(ReadingTheme.light.scheme, .light)
        var type = StoryType()
        XCTAssertEqual(type.size.factor, 1)
        XCTAssertEqual(type.gap.points, 8)
        type.size = .extra
        XCTAssertEqual(type.gap.points, 8)
        type.gap = .narrow
        XCTAssertEqual(type.size, .extra)
        XCTAssertGreaterThan(ReadingSize.small.factor, 0)
        for (a, b) in zip(ReadingSize.allCases, ReadingSize.allCases.dropFirst()) {
            XCTAssertLessThan(a.factor, b.factor)
        }
        for (a, b) in zip(ReadingGap.allCases, ReadingGap.allCases.dropFirst()) {
            XCTAssertLessThan(a.points, b.points)
        }
    }

    @MainActor func testReadingColorsInBothAppearances() {
        for mode: UIUserInterfaceStyle in [.light, .dark] {
            let traits = UITraitCollection(userInterfaceStyle: mode)
            func luminance(_ color: Color) -> CGFloat {
                var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
                let resolved = UIColor(color).resolvedColor(with: traits)
                XCTAssertTrue(resolved.getRed(&r, green: &g, blue: &b, alpha: &a))
                func linear(_ c: CGFloat) -> CGFloat {
                    c <= 0.04045 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4)
                }
                return 0.2126 * linear(r) + 0.7152 * linear(g) + 0.0722 * linear(b)
            }
            let pairs: [(Color, Color)] = [(.paper, .pine), (.surface, .pine), (.reply, .pine),
                                            (.warningText, .paper), (.warningText, .surface),
                                            (.onAccent, .pine), (.white, .cover)]
            for (background, foreground) in pairs {
                let x = luminance(background), y = luminance(foreground)
                XCTAssertGreaterThanOrEqual((max(x, y) + 0.05) / (min(x, y) + 0.05), 4.5)
            }
        }
    }
}
