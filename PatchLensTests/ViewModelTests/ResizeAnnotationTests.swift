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

    /// Inspector の数値欄: 指定した役割の矩形だけを書き換え、1px 未満・非有限値は無視する。
    @MainActor
    func testSetAnnotationRectUpdatesRequestedRoleAndRejectsInvalidSize() {
        let vm = makeViewModel(targetRect: original, beforeRect: original)
        let next = RectValue(x: 5, y: 6, width: 70, height: 80)

        vm.setAnnotationRect(next, for: .target, id: "A1")
        XCTAssertEqual(vm.project.annotations[0].targetRect, next)
        XCTAssertEqual(vm.project.annotations[0].beforeRect, original)

        vm.setAnnotationRect(RectValue(x: 5, y: 6, width: 0, height: 80), for: .target, id: "A1")
        vm.setAnnotationRect(RectValue(x: .infinity, y: 6, width: 70, height: 80), for: .target, id: "A1")
        XCTAssertEqual(vm.project.annotations[0].targetRect, next)
    }

    /// 矢印キー: 選択中の注釈だけを画像座標で動かし、callout も追従させる。
    @MainActor
    func testNudgeSelectedAnnotationMovesRectAndCallout() throws {
        let vm = makeViewModel(targetRect: original)
        vm.project.annotations[0].callout = Callout(
            labelPosition: PointValue(x: 10, y: 10),
            arrowStart: PointValue(x: 12, y: 12),
            arrowEnd: PointValue(x: 20, y: 30)
        )
        XCTAssertFalse(vm.nudgeSelectedAnnotations(by: CGSize(width: 10, height: 0)))

        vm.selectAnnotation("A1")
        XCTAssertTrue(vm.nudgeSelectedAnnotations(by: CGSize(width: 10, height: -1)))

        XCTAssertEqual(vm.project.annotations[0].targetRect, RectValue(x: 30, y: 29, width: 40, height: 50))
        let callout = try XCTUnwrap(vm.project.annotations[0].callout)
        XCTAssertEqual(callout.labelPosition, PointValue(x: 20, y: 9))
        XCTAssertEqual(callout.arrowEnd, PointValue(x: 30, y: 29))
    }

    /// Inspector の数値欄: 有限でも保存形式で表現できない座標（Int を超える値・端点のオーバーフロー）は
    /// 受け付けない。受け付けると Markdown 出力の px 変換でトラップし、保存した project.json も読み込めない。
    @MainActor
    func testSetAnnotationRectRejectsCoordinatesThatCannotBePersisted() throws {
        let vm = makeViewModel(targetRect: original)

        vm.setAnnotationRect(RectValue(x: 1e19, y: 6, width: 70, height: 80), for: .target, id: "A1")
        vm.setAnnotationRect(RectValue(x: 9.0e18, y: 6, width: 1e18, height: 80), for: .target, id: "A1")
        XCTAssertEqual(vm.project.annotations[0].targetRect, original)

        // 矩形は表現できても、追従させた callout が表現範囲を超える場合は矩形も callout も変えない。
        let callout = Callout(
            labelPosition: PointValue(x: 9.0e18, y: 10),
            arrowStart: PointValue(x: 12, y: 12),
            arrowEnd: PointValue(x: 20, y: 30)
        )
        vm.project.annotations[0].callout = callout
        vm.setAnnotationRect(RectValue(x: 5e17, y: 30, width: 40, height: 50), for: .target, id: "A1")
        XCTAssertEqual(vm.project.annotations[0].targetRect, original)
        XCTAssertEqual(vm.project.annotations[0].callout, callout)

        // 受け付けた値は保存形式の検証を通り、Markdown へ出力できる（出力対象は confirmed のみ）。
        vm.project.annotations[0].callout = nil
        vm.project.annotations[0].status = .confirmed
        vm.project.annotations[0].instruction = "Align the card."
        let accepted = RectValue(x: 4096, y: -12, width: 70, height: 80)
        vm.setAnnotationRect(accepted, for: .target, id: "A1")
        let decoded = try JSONDecoder().decode(Annotation.self, from: JSONEncoder().encode(vm.project.annotations[0]))
        XCTAssertEqual(decoded.targetRect, accepted)
        XCTAssertNoThrow(try MarkdownRenderer().render(project: vm.project, imageSize: CGSize(width: 100, height: 100)))
    }

    /// 矢印キー移動はドラッグ移動と同じく、矩形以外の形状（arrow の callout・freehand の軌跡）も動かす。
    @MainActor
    func testNudgeMovesArrowAndFreehandGeometryLikeDrag() throws {
        let vm = ProjectViewModel()
        let arrowStart = PointValue(x: 10, y: 10)
        let arrowEnd = PointValue(x: 10, y: 60)
        vm.project.annotations = [
            Annotation(
                id: "A1", type: .note, mode: .single,
                targetRect: RectValue(x: 10, y: 10, width: 0, height: 50),
                beforeRect: nil, afterRect: nil,
                callout: Callout(labelPosition: arrowStart, arrowStart: arrowStart, arrowEnd: arrowEnd),
                instruction: "", before: nil, after: nil, priority: .medium, classification: nil,
                doNotChange: false, tags: [], status: .candidate, shape: .arrow
            ),
            Annotation(
                id: "A2", type: .note, mode: .single,
                targetRect: RectValue(x: 100, y: 100, width: 20, height: 10),
                beforeRect: nil, afterRect: nil, callout: nil,
                instruction: "", before: nil, after: nil, priority: .medium, classification: nil,
                doNotChange: false, tags: [], status: .candidate, shape: .freehand,
                pathPoints: [PointValue(x: 100, y: 100), PointValue(x: 120, y: 110)]
            )
        ]
        vm.selectedAnnotationIDs = ["A1", "A2"]

        XCTAssertTrue(vm.nudgeSelectedAnnotations(by: CGSize(width: 10, height: 0)))

        let arrow = vm.project.annotations[0]
        XCTAssertEqual(arrow.targetRect, RectValue(x: 20, y: 10, width: 0, height: 50))
        XCTAssertEqual(arrow.callout?.arrowStart, PointValue(x: 20, y: 10))
        XCTAssertEqual(arrow.callout?.arrowEnd, PointValue(x: 20, y: 60))
        let freehand = vm.project.annotations[1]
        XCTAssertEqual(freehand.targetRect, RectValue(x: 110, y: 100, width: 20, height: 10))
        XCTAssertEqual(freehand.pathPoints, [PointValue(x: 110, y: 100), PointValue(x: 130, y: 110)])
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

    /// ハンドルのヒット領域（24pt）は角より広い。角から離れた位置をクリックしただけで
    /// 角がポインタへ跳ばないよう、ハンドル操作はドラッグ量で角を動かす。
    @MainActor
    func testHandleClickWithoutDragKeepsRect() throws {
        let mapper = CoordinateMapper(viewOrigin: CGPoint(x: 40, y: 25), zoom: 0.25, imageScale: 1)
        let vm = makeViewModel(targetRect: original)

        vm.resizeAnnotation(
            id: "A1", from: original, handle: .bottomRight,
            viewTranslation: .zero, mapper: mapper, imageBounds: bounds
        )

        XCTAssertEqual(vm.project.annotations[0].targetRect, original)
    }

    @MainActor
    func testHandleDragMovesCornerByTranslation() throws {
        let mapper = CoordinateMapper(viewOrigin: CGPoint(x: 40, y: 25), zoom: 0.5, imageScale: 2)
        let vm = makeViewModel(targetRect: original)

        // 2.5pt は zoom 0.5・imageScale 2 で画像 10px。
        vm.resizeAnnotation(
            id: "A1", from: original, handle: .bottomRight,
            viewTranslation: CGSize(width: 2.5, height: -1.25), mapper: mapper, imageBounds: bounds
        )

        let resized = try XCTUnwrap(vm.project.annotations[0].targetRect)
        XCTAssertEqual(resized.x, original.x, accuracy: 0.001)
        XCTAssertEqual(resized.y, original.y, accuracy: 0.001)
        XCTAssertEqual(resized.width, original.width + 10, accuracy: 0.001)
        XCTAssertEqual(resized.height, original.height - 5, accuracy: 0.001)
    }

    /// ドラッグして元の位置へ戻した場合は、境界外の矩形でも元の矩形に戻す。
    @MainActor
    func testHandleDragBackToStartRestoresRect() throws {
        let outside = RectValue(x: 180, y: 30, width: 40, height: 50)
        let vm = makeViewModel(targetRect: outside)

        vm.resizeAnnotation(
            id: "A1", from: outside, handle: .bottomRight,
            viewTranslation: CGSize(width: -30, height: 0), mapper: CoordinateMapper(), imageBounds: bounds
        )
        XCTAssertNotEqual(vm.project.annotations[0].targetRect, outside)
        vm.resizeAnnotation(
            id: "A1", from: outside, handle: .bottomRight,
            viewTranslation: .zero, mapper: CoordinateMapper(), imageBounds: bounds
        )

        XCTAssertEqual(vm.project.annotations[0].targetRect, outside)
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
