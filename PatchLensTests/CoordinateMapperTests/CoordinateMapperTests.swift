import XCTest
@testable import PatchLens

/// 画像座標 <-> View 座標変換の正確性（docs/spec/10 テスト対象）。
final class CoordinateMapperTests: XCTestCase {
    func testImageToViewIdentity() {
        let mapper = CoordinateMapper(viewOrigin: .zero, zoom: 1.0, imageScale: 1.0)
        let rect = RectValue(x: 10, y: 20, width: 100, height: 40)
        let viewRect = mapper.imageToView(rect)
        XCTAssertEqual(viewRect, CGRect(x: 10, y: 20, width: 100, height: 40))
    }

    func testRoundTripWithZoomAndScale() {
        let mapper = CoordinateMapper(viewOrigin: CGPoint(x: 5, y: 5), zoom: 2.0, imageScale: 2.0)
        let rect = RectValue(x: 100, y: 200, width: 60, height: 80)
        let back = mapper.viewToImage(mapper.imageToView(rect))
        XCTAssertEqual(back.x, rect.x, accuracy: 0.0001)
        XCTAssertEqual(back.y, rect.y, accuracy: 0.0001)
        XCTAssertEqual(back.width, rect.width, accuracy: 0.0001)
        XCTAssertEqual(back.height, rect.height, accuracy: 0.0001)
    }
}
