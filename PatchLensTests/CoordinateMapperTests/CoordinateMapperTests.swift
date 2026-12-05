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

    func testZoomAroundAnchorPreservesAnchorImagePoint() {
        let containerSize = CGSize(width: 1000, height: 800)
        let imageSize = CGSize(width: 2000, height: 1600)
        var canvasState = CanvasState()

        func makeMapper(state: CanvasState) -> CoordinateMapper {
            let widthScale = containerSize.width / imageSize.width
            let heightScale = containerSize.height / imageSize.height
            let fitZoom = max(0.0001, min(widthScale, heightScale))
            let effectiveZoom = fitZoom * state.zoom
            let renderedSize = CGSize(width: imageSize.width * effectiveZoom, height: imageSize.height * effectiveZoom)
            let origin = CGPoint(
                x: (containerSize.width - renderedSize.width) / 2 + state.panOffset.width,
                y: (containerSize.height - renderedSize.height) / 2 + state.panOffset.height
            )
            return CoordinateMapper(viewOrigin: origin, zoom: effectiveZoom, imageScale: 1.0)
        }

        let mapper1 = makeMapper(state: canvasState)
        let anchor = CGPoint(x: 300, y: 400)
        let imagePointRectBefore = mapper1.viewToImage(CGRect(origin: anchor, size: .zero))

        let factor: CGFloat = 1.5
        let oldZoom = canvasState.zoom
        let newZoom = oldZoom * factor
        let f = newZoom / oldZoom
        let imageCenter = CGPoint(
            x: containerSize.width / 2 + canvasState.panOffset.width,
            y: containerSize.height / 2 + canvasState.panOffset.height
        )
        canvasState.zoom = newZoom
        canvasState.panOffset.width += (1 - f) * (anchor.x - imageCenter.x)
        canvasState.panOffset.height += (1 - f) * (anchor.y - imageCenter.y)

        let mapper2 = makeMapper(state: canvasState)
        let viewPointAfter = mapper2.imageToView(imagePointRectBefore).origin

        XCTAssertEqual(viewPointAfter.x, anchor.x, accuracy: 0.0001)
        XCTAssertEqual(viewPointAfter.y, anchor.y, accuracy: 0.0001)
    }

    func testImageDeltaToViewIsInverseOfScaleDragDelta() {
        let combinations: [(zoom: CGFloat, imageScale: CGFloat)] = [
            (1.0, 1.0),
            (2.0, 2.0),
            (0.5, 2.0),
            (1.75, 3.0),
            (0.25, 1.5),
        ]
        let deltas: [CGSize] = [
            CGSize(width: 0, height: 0),
            CGSize(width: 24, height: -15),
            CGSize(width: -120.5, height: 64.25),
        ]

        for (zoom, imageScale) in combinations {
            let mapper = CoordinateMapper(viewOrigin: CGPoint(x: 40, y: 80), zoom: zoom, imageScale: imageScale)
            for delta in deltas {
                let roundTrippedView = mapper.imageDeltaToView(mapper.scaleDragDelta(delta))
                XCTAssertEqual(roundTrippedView.width, delta.width, accuracy: 0.0001)
                XCTAssertEqual(roundTrippedView.height, delta.height, accuracy: 0.0001)

                let roundTrippedImage = mapper.scaleDragDelta(mapper.imageDeltaToView(delta))
                XCTAssertEqual(roundTrippedImage.width, delta.width, accuracy: 0.0001)
                XCTAssertEqual(roundTrippedImage.height, delta.height, accuracy: 0.0001)
            }
        }
    }
}
