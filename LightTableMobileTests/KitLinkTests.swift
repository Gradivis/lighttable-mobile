import LightTableKit
import XCTest

/// Guards the K0 package rewire: LightTableKit resolves from the pinned worktree and links into the app.
final class KitLinkTests: XCTestCase {
    func testLightTableKitLinks() {
        XCTAssertFalse(CropShape.allCases.isEmpty)
    }
}
