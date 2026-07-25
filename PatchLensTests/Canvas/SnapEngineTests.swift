import XCTest
import CoreGraphics
@testable import PatchLens

final class SnapEngineTests: XCTestCase {
    func testSnapEngineDetectsVerticalAlignment() {
        let target = CGRect(x: 102, y: 50, width: 100, height: 100)
        let other = CGRect(x: 100, y: 200, width: 80, height: 80)

        let result = SnapEngine.snap(targetRect: target, otherRects: [other], threshold: 6.0)

        XCTAssertEqual(result.snappedRect.minX, 100, "Left edge should snap from 102 to 100")
        XCTAssertFalse(result.guides.isEmpty, "Snap guide should be generated")
        XCTAssertEqual(result.guides.first?.orientation, .vertical)
        XCTAssertEqual(result.guides.first?.position, 100)
    }

    func testSnapEngineDetectsHorizontalCenterAlignment() {
        // target midY: 100 + 50 = 150
        let target = CGRect(x: 50, y: 101, width: 100, height: 100)
        let other = CGRect(x: 200, y: 110, width: 100, height: 80) // midY: 110 + 40 = 150

        let result = SnapEngine.snap(targetRect: target, otherRects: [other], threshold: 6.0)

        XCTAssertEqual(result.snappedRect.minY, 100, "MidY should snap to 150")
        XCTAssertFalse(result.guides.isEmpty)
        XCTAssertEqual(result.guides.first?.orientation, .horizontal)
        XCTAssertTrue(result.guides.first?.isCenter ?? false)
    }

    func testSnapEngineIgnoresDistantRects() {
        let target = CGRect(x: 50, y: 50, width: 100, height: 100)
        let other = CGRect(x: 200, y: 200, width: 100, height: 100)

        let result = SnapEngine.snap(targetRect: target, otherRects: [other], threshold: 6.0)

        XCTAssertEqual(result.snappedRect, target)
        XCTAssertTrue(result.guides.isEmpty)
    }
}
