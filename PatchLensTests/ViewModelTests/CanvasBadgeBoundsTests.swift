import XCTest
import CoreGraphics
@testable import PatchLens

/// パネル下端へ伸びる注釈の ID が clip されず、描画位置で選択できることを検証する。
final class CanvasBadgeBoundsTests: XCTestCase {
    @MainActor
    func testAnnotationSideBadgeIsSelectableInEveryPanelRole() throws {
        let bounds = CGRect(x: 0, y: 0, width: 300, height: 220)
        let mapper = CoordinateMapper(viewBounds: bounds)
        let target = CGRect(x: 0, y: 0, width: 80, height: 200)
        let roles: [AnnotationRectRole] = [.target, .before, .after, .variant(key: "v1")]

        for role in roles {
            let viewModel = ProjectViewModel()
            let annotation: Annotation
            if case .variant(let key) = role {
                annotation = try XCTUnwrap(viewModel.addVariantRectAnnotation(viewRect: target, variantKey: key, mapper: mapper))
            } else {
                annotation = try XCTUnwrap(viewModel.addRectangleAnnotation(viewRect: target, mapper: mapper, rectRole: role))
            }
            // (100, 100) は対象矩形の外、パネル内へ退避した右側バッジの内部。
            // 疑似無限 bounds では下側 y=204 が選ばれるため、この点では選択できない。
            XCTAssertEqual(
                viewModel.annotationID(atViewPoint: CGPoint(x: 100, y: 100), mapper: mapper, rectRole: role),
                annotation.id
            )
        }
    }

    @MainActor
    func testRedactionSideBadgeIsSelectable() {
        let mapper = CoordinateMapper(viewBounds: CGRect(x: 0, y: 0, width: 300, height: 220))
        let viewModel = ProjectViewModel()
        let redaction = viewModel.addRedaction(from: .zero, to: CGPoint(x: 80, y: 200), mapper: mapper)

        XCTAssertEqual(
            viewModel.redactionID(atViewPoint: CGPoint(x: 100, y: 100), mapper: mapper),
            redaction.id
        )
    }

    @MainActor
    func testCanvasMapperKeepsActualPanelBoundsAcrossZoomAndPan() {
        let viewModel = ProjectViewModel()
        let canvas = AnnotatedCanvasView(viewModel: viewModel)
        let panelSizes = [CGSize(width: 300, height: 220), CGSize(width: 1200, height: 800)]

        for panelSize in panelSizes {
            for zoom in [CGFloat(0.25), 1, 8] {
                viewModel.setZoom(zoom)
                viewModel.canvasState.panOffset = CGSize(width: -100, height: 50)
                let mapper = canvas.makeMapper(containerSize: panelSize, imageSize: CGSize(width: 600, height: 400))
                XCTAssertEqual(mapper.viewBounds, CGRect(origin: .zero, size: panelSize))
            }
        }
    }
}
