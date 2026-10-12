import XCTest
import CoreGraphics
@testable import PatchLens

/// 選択ハンドルによる矩形リサイズの境界値・ViewModel 統合テスト。
final class ResizeAnnotationTests: XCTestCase {
    private let original = RectValue(x: 20, y: 30, width: 40, height: 50)
    private let bounds = CGRect(x: 0, y: 0, width: 200, height: 160)

    func testEachHandleKeepsOppositeCornerFixed() {
        let cases: [(AnnotationResizeHandle, CGPoint, RectValue)] = [
            (.topLeft, CGPoint(x: 5, y: 10), RectValue(x: 5, y: 10, width: 55, height: 70)),
            (.topRight, CGPoint(x: 90, y: 10), RectValue(x: 20, y: 10, width: 70, height: 70)),
            (.bottomLeft, CGPoint(x: 5, y: 100), RectValue(x: 5, y: 30, width: 55, height: 70)),
            (.bottomRight, CGPoint(x: 90, y: 100), RectValue(x: 20, y: 30, width: 70, height: 70))
        ]

        for (handle, point, expected) in cases {
            let result = ProjectViewModel.resizedRect(
                original, dragging: handle, to: point, minimumSize: 8, bounds: bounds
            )
            XCTAssertEqual(result, expected, "failed handle: \(handle)")
        }
    }

    func testDraggingAcrossOppositeCornerNormalizesRect() {
        let result = ProjectViewModel.resizedRect(
            original,
            dragging: .topLeft,
            to: CGPoint(x: 100, y: 120),
            minimumSize: 8,
            bounds: bounds
        )

        XCTAssertEqual(result, RectValue(x: 60, y: 80, width: 40, height: 40))
        XCTAssertGreaterThan(result.width, 0)
        XCTAssertGreaterThan(result.height, 0)
    }

    func testDraggingOutsideImageClampsBothAxesToBounds() {
        let upperLeft = ProjectViewModel.resizedRect(
            original,
            dragging: .topLeft,
            to: CGPoint(x: -100, y: -100),
            minimumSize: 8,
            bounds: bounds
        )
        let lowerRight = ProjectViewModel.resizedRect(
            original,
            dragging: .bottomRight,
            to: CGPoint(x: 500, y: 500),
            minimumSize: 8,
            bounds: bounds
        )

        XCTAssertEqual(upperLeft, RectValue(x: 0, y: 0, width: 60, height: 80))
        XCTAssertEqual(lowerRight, RectValue(x: 20, y: 30, width: 180, height: 130))
    }

    @MainActor
    func testMinimumSizeRemainsEightViewPointsAcrossMapperScales() throws {
        let cases = [
            CoordinateMapper(viewOrigin: .zero, zoom: 2, imageScale: 1),
            CoordinateMapper(viewOrigin: CGPoint(x: 40, y: 25), zoom: 0.5, imageScale: 2)
        ]

        for mapper in cases {
            let vm = makeViewModel(targetRect: original)
            let anchor = CGPoint(x: original.x, y: original.y)
            let nearAnchor = mapper.imageToView(RectValue(
                x: anchor.x + 0.01, y: anchor.y + 0.01, width: 0, height: 0
            )).origin

            vm.resizeAnnotation(
                id: "A1",
                from: original,
                handle: .bottomRight,
                toViewPoint: nearAnchor,
                mapper: mapper,
                imageBounds: bounds
            )

            let resized = try XCTUnwrap(vm.project.annotations[0].targetRect)
            let displayed = mapper.imageToView(resized)
            XCTAssertEqual(displayed.width, 8, accuracy: 0.001, "zoom=\(mapper.zoom), scale=\(mapper.imageScale)")
            XCTAssertEqual(displayed.height, 8, accuracy: 0.001, "zoom=\(mapper.zoom), scale=\(mapper.imageScale)")
        }
    }

    @MainActor
    func testResizeUpdatesOnlyRequestedRectRole() {
        let target = RectValue(x: 1, y: 2, width: 10, height: 12)
        let before = RectValue(x: 20, y: 30, width: 40, height: 50)
        let after = RectValue(x: 80, y: 90, width: 30, height: 20)
        let roles: [(AnnotationRectRole, RectValue)] = [
            (.target, target), (.before, before), (.after, after)
        ]

        for (role, source) in roles {
            let vm = makeViewModel(targetRect: target, beforeRect: before, afterRect: after)
            vm.resizeAnnotation(
                id: "A1",
                from: source,
                handle: .bottomRight,
                toViewPoint: CGPoint(x: source.x + source.width + 10, y: source.y + source.height + 10),
                mapper: CoordinateMapper(),
                rectRole: role,
                imageBounds: bounds
            )

            let changed = vm.project.annotations[0]
            XCTAssertEqual(changed.targetRect == target, role != .target)
            XCTAssertEqual(changed.beforeRect == before, role != .before)
            XCTAssertEqual(changed.afterRect == after, role != .after)
        }
    }

    @MainActor
    func testResizeMoveSourceRecomputesDeltaFromNewCenter() throws {
        let source = RectValue(x: 20, y: 30, width: 40, height: 50)
        let destination = RectValue(x: 100, y: 110, width: 40, height: 50)
        let vm = makeViewModel(targetRect: source, destinationRect: destination)

        vm.resizeAnnotation(
            id: "A1",
            from: source,
            handle: .bottomRight,
            toViewPoint: CGPoint(x: 80, y: 100),
            mapper: CoordinateMapper(),
            imageBounds: bounds
        )

        let changed = vm.project.annotations[0]
        XCTAssertEqual(changed.targetRect, RectValue(x: 20, y: 30, width: 60, height: 70))
        XCTAssertEqual(try XCTUnwrap(changed.moveDelta).dx, 70, accuracy: 0.001)
        XCTAssertEqual(try XCTUnwrap(changed.moveDelta).dy, 70, accuracy: 0.001)
    }

    @MainActor
    func testResizeUndoRedoRoundTrip() throws {
        let vm = ProjectViewModel()
        vm.newProject(mode: .single)
        let annotation = try XCTUnwrap(vm.addRectangleAnnotation(
            viewRect: CGRect(x: 20, y: 30, width: 40, height: 50),
            mapper: CoordinateMapper()
        ))
        vm.commitUndoCheckpoint()

        vm.resizeAnnotation(
            id: annotation.id,
            from: try XCTUnwrap(annotation.targetRect),
            handle: .bottomRight,
            toViewPoint: CGPoint(x: 90, y: 110),
            mapper: CoordinateMapper(),
            imageBounds: bounds
        )
        vm.commitUndoCheckpoint()
        XCTAssertEqual(vm.project.annotations[0].targetRect, RectValue(x: 20, y: 30, width: 70, height: 80))

        vm.undo()
        XCTAssertEqual(vm.project.annotations[0].targetRect, annotation.targetRect)
        vm.redo()
        XCTAssertEqual(vm.project.annotations[0].targetRect, RectValue(x: 20, y: 30, width: 70, height: 80))
    }

    @MainActor
    func testResizeIgnoresNonRectShapeAndUnknownID() {
        let vm = makeViewModel(targetRect: original, shape: .arrow)

        vm.resizeAnnotation(
            id: "A1", from: original, handle: .bottomRight,
            toViewPoint: CGPoint(x: 100, y: 100), mapper: CoordinateMapper(), imageBounds: bounds
        )
        vm.resizeAnnotation(
            id: "missing", from: original, handle: .bottomRight,
            toViewPoint: CGPoint(x: 100, y: 100), mapper: CoordinateMapper(), imageBounds: bounds
        )

        XCTAssertEqual(vm.project.annotations[0].targetRect, original)
    }

    @MainActor
    private func makeViewModel(
        targetRect: RectValue?,
        beforeRect: RectValue? = nil,
        afterRect: RectValue? = nil,
        destinationRect: RectValue? = nil,
        shape: AnnotationShape = .rect
    ) -> ProjectViewModel {
        let vm = ProjectViewModel()
        let moveDelta: MoveDelta?
        if let source = targetRect, let destination = destinationRect {
            moveDelta = MoveDelta(
                dx: destination.x + destination.width / 2 - source.x - source.width / 2,
                dy: destination.y + destination.height / 2 - source.y - source.height / 2
            )
        } else {
            moveDelta = nil
        }
        vm.project.annotations = [Annotation(
            id: "A1", type: destinationRect == nil ? .layout : .move, mode: .single,
            targetRect: targetRect, beforeRect: beforeRect, afterRect: afterRect,
            callout: nil, instruction: "", before: nil, after: nil,
            priority: .medium, classification: nil, doNotChange: false,
            tags: [], status: .candidate, shape: shape,
            destinationRect: destinationRect,
            moveDelta: moveDelta
        )]
        return vm
    }
}
