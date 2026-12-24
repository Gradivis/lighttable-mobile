import SwiftUI
import XCTest
import DesignKit

final class DesignKitTests: XCTestCase {
    func testTokensArePublicAndKeepTheirValues() {
        XCTAssertEqual(Theme.Radius.card, 18)
        XCTAssertEqual(Theme.Space.m, 16)
        XCTAssertEqual(Theme.TypeSize.body, 15)
        XCTAssertEqual(Theme.Grey.g0.white, 0.04)
        XCTAssertEqual(Theme.Grey.allCases.count, 10)
        XCTAssertEqual(Theme.Glass.tint, 0.18)
    }

    func testGlassResolution() {
        XCTAssertEqual(GlassRendering.resolve(reduceTransparency: true, nativeGlass: true), .opaque)
        XCTAssertEqual(GlassRendering.resolve(reduceTransparency: false, nativeGlass: true), .native)
        XCTAssertEqual(GlassRendering.resolve(reduceTransparency: false, nativeGlass: false), .material)
    }

    func testBackdropChoiceRoundTrip() {
        for preset in BackdropPreset.allCases {
            XCTAssertEqual(BackdropChoice(stored: BackdropChoice.preset(preset).stored), .preset(preset))
        }
        XCTAssertEqual(BackdropChoice(stored: "image"), .image)
        XCTAssertEqual(BackdropSettings.effective(.image, imageExists: false), .preset(.neutral))
    }

    func testGlitchCurveBounds() {
        XCTAssertEqual(GlitchCurve.value(at: 0), 0)
        XCTAssertEqual(GlitchCurve.value(at: 1), 0)
        XCTAssertEqual(GlitchCurve.value(at: 0.12), 1, accuracy: 0.001)
        XCTAssertEqual(RowPosition.at(0, of: 3), .first)
    }
}
