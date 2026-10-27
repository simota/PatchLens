import XCTest
import CoreGraphics
@testable import PatchLens

@MainActor
final class MultiSelectionTests: XCTestCase {
    func testMultiSelectionToggleAndClear() throws {
        let vm = ProjectViewModel(project: .empty(mode: .single))
        let mapper = CoordinateMapper()

        let a1 = try XCTUnwrap(vm.addRectangleAnnotation(viewRect: CGRect(x: 10, y: 10, width: 50, height: 50), mapper: mapper))
        let a2 = try XCTUnwrap(vm.addRectangleAnnotation(viewRect: CGRect(x: 100, y: 100, width: 50, height: 50), mapper: mapper))

        XCTAssertEqual(vm.selectedAnnotationIDs, [a2.id])

        // Shift + Click で a1 を追加選択
        vm.selectAnnotation(a1.id, multiSelect: true)
        XCTAssertEqual(vm.selectedAnnotationIDs, [a1.id, a2.id])

        // 一括削除
        vm.deleteSelectedAnnotations()
        XCTAssertTrue(vm.project.annotations.isEmpty)
        XCTAssertTrue(vm.selectedAnnotationIDs.isEmpty)
    }

    func testMarqueeSelectionIntersectsAnnotations() throws {
        let vm = ProjectViewModel(project: .empty(mode: .single))
        let mapper = CoordinateMapper()

        let a1 = try XCTUnwrap(vm.addRectangleAnnotation(viewRect: CGRect(x: 10, y: 10, width: 50, height: 50), mapper: mapper))
        _ = vm.addRectangleAnnotation(viewRect: CGRect(x: 200, y: 200, width: 50, height: 50), mapper: mapper)

        // a1 だけを覆うラバーバンド領域
        let marquee = CGRect(x: 0, y: 0, width: 70, height: 70)
        vm.selectAnnotations(inViewRect: marquee, mapper: mapper)

        XCTAssertEqual(vm.selectedAnnotationIDs, [a1.id])
    }

    func testGrabbingSelectedAnnotationPreservesGroupForMovement() throws {
        let vm = ProjectViewModel(project: .empty(mode: .single))
        let mapper = CoordinateMapper()
        let a1 = try XCTUnwrap(vm.addRectangleAnnotation(viewRect: CGRect(x: 10, y: 10, width: 50, height: 50), mapper: mapper))
        let a2 = try XCTUnwrap(vm.addRectangleAnnotation(viewRect: CGRect(x: 200, y: 200, width: 50, height: 50), mapper: mapper))
        vm.selectAnnotation(a1.id, multiSelect: true)
        let canvas = AnnotatedCanvasView(viewModel: vm)

        canvas.beginAnnotationGrab(a2.id, multiSelect: false)
        vm.moveAnnotation(id: a2.id, viewTranslation: CGSize(width: 20, height: 30), mapper: mapper)
        canvas.finishAnnotationGrab(isTap: false)

        XCTAssertEqual(vm.selectedAnnotationIDs, [a1.id, a2.id])
        XCTAssertEqual(vm.selectedAnnotationID, a2.id)
        let movedFirst = try XCTUnwrap(vm.project.annotations.first { $0.id == a1.id }?.targetRect)
        let movedSecond = try XCTUnwrap(vm.project.annotations.first { $0.id == a2.id }?.targetRect)
        XCTAssertEqual(movedFirst, RectValue(x: 30, y: 40, width: 50, height: 50))
        XCTAssertEqual(movedSecond, RectValue(x: 220, y: 230, width: 50, height: 50))
    }

    func testShiftClickDeselectsWithoutRestoringGrabbedAnnotation() throws {
        let vm = ProjectViewModel(project: .empty(mode: .single))
        let mapper = CoordinateMapper()
        let a1 = try XCTUnwrap(vm.addRectangleAnnotation(viewRect: CGRect(x: 10, y: 10, width: 50, height: 50), mapper: mapper))
        let a2 = try XCTUnwrap(vm.addRectangleAnnotation(viewRect: CGRect(x: 200, y: 200, width: 50, height: 50), mapper: mapper))
        vm.selectAnnotation(a1.id, multiSelect: true)
        let canvas = AnnotatedCanvasView(viewModel: vm)

        canvas.beginAnnotationGrab(a1.id, multiSelect: true)
        canvas.finishAnnotationGrab(isTap: true)

        XCTAssertEqual(vm.selectedAnnotationIDs, [a2.id])
        XCTAssertEqual(vm.selectedAnnotationID, a2.id)

        canvas.beginAnnotationGrab(a2.id, multiSelect: true)
        canvas.finishAnnotationGrab(isTap: true)

        XCTAssertTrue(vm.selectedAnnotationIDs.isEmpty)
        XCTAssertNil(vm.selectedAnnotationID)
    }

    func testGrabbingUnselectedAnnotationReplacesPreviousSelection() throws {
        let vm = ProjectViewModel(project: .empty(mode: .single))
        let mapper = CoordinateMapper()
        let a1 = try XCTUnwrap(vm.addRectangleAnnotation(viewRect: CGRect(x: 10, y: 10, width: 50, height: 50), mapper: mapper))
        let a2 = try XCTUnwrap(vm.addRectangleAnnotation(viewRect: CGRect(x: 200, y: 200, width: 50, height: 50), mapper: mapper))
        let canvas = AnnotatedCanvasView(viewModel: vm)
        vm.selectTool(.rectangle)

        canvas.beginAnnotationGrab(a1.id, multiSelect: false)
        canvas.finishAnnotationGrab(isTap: true)

        XCTAssertEqual(vm.selectedAnnotationIDs, [a1.id])
        XCTAssertEqual(vm.selectedAnnotationID, a1.id)
        XCTAssertFalse(vm.selectedAnnotationIDs.contains(a2.id))
        XCTAssertEqual(vm.canvasState.tool, .select)
    }

    func testShiftMarqueeShrinkingKeepsOnlyInitialAndCurrentSelections() throws {
        let vm = ProjectViewModel(project: .empty(mode: .single))
        let mapper = CoordinateMapper()
        let a1 = try XCTUnwrap(vm.addRectangleAnnotation(viewRect: CGRect(x: 10, y: 10, width: 50, height: 50), mapper: mapper))
        let a2 = try XCTUnwrap(vm.addRectangleAnnotation(viewRect: CGRect(x: 200, y: 200, width: 50, height: 50), mapper: mapper))
        let initial = try XCTUnwrap(vm.addRectangleAnnotation(viewRect: CGRect(x: 400, y: 400, width: 50, height: 50), mapper: mapper))
        let canvas = AnnotatedCanvasView(viewModel: vm)
        let initialSelection: Set<Annotation.ID> = [initial.id]

        canvas.updateMarqueeSelection(
            in: CGRect(x: 0, y: 0, width: 300, height: 300),
            mapper: mapper, rectRole: .target,
            initialSelectionIDs: initialSelection, multiSelect: true
        )
        XCTAssertEqual(vm.selectedAnnotationIDs, [a1.id, a2.id, initial.id])

        canvas.updateMarqueeSelection(
            in: CGRect(x: 0, y: 0, width: 70, height: 70),
            mapper: mapper, rectRole: .target,
            initialSelectionIDs: initialSelection, multiSelect: true
        )
        XCTAssertEqual(vm.selectedAnnotationIDs, [a1.id, initial.id])

        canvas.updateMarqueeSelection(
            in: .zero,
            mapper: mapper, rectRole: .target,
            initialSelectionIDs: initialSelection, multiSelect: true
        )
        XCTAssertEqual(vm.selectedAnnotationIDs, initialSelection)
        XCTAssertEqual(vm.selectedAnnotationID, initial.id)
    }

    func testSlowCumulativeDragCanLeaveSnapAlignment() throws {
        let vm = ProjectViewModel(project: .empty(mode: .single))
        let mapper = CoordinateMapper()
        let dragged = try XCTUnwrap(vm.addRectangleAnnotation(viewRect: CGRect(x: 100, y: 20, width: 50, height: 50), mapper: mapper))
        _ = vm.addRectangleAnnotation(viewRect: CGRect(x: 100, y: 200, width: 50, height: 50), mapper: mapper)
        let original = try XCTUnwrap(dragged.targetRect)
        let canvas = AnnotatedCanvasView(viewModel: vm)
        canvas.beginAnnotationGrab(dragged.id, multiSelect: false)

        // 各イベントは 1pt だけ進む。累積位置がスナップ閾値を超えれば吸着から抜けられる。
        for distance in 1...10 {
            canvas.moveGrabbedAnnotation(
                dragged.id, from: original,
                viewTranslation: CGSize(width: CGFloat(distance), height: 0),
                mapper: mapper, rectRole: .target
            )
        }

        let moved = try XCTUnwrap(vm.project.annotations.first { $0.id == dragged.id }?.targetRect)
        XCTAssertEqual(moved.x, 110, accuracy: 0.001)
        XCTAssertEqual(moved.y, original.y, accuracy: 0.001)
    }

    func testClickDoesNotSnapOrMoveAnnotation() throws {
        let vm = ProjectViewModel(project: .empty(mode: .single))
        let mapper = CoordinateMapper()
        let tapped = try XCTUnwrap(vm.addRectangleAnnotation(viewRect: CGRect(x: 102, y: 20, width: 50, height: 50), mapper: mapper))
        _ = vm.addRectangleAnnotation(viewRect: CGRect(x: 100, y: 200, width: 50, height: 50), mapper: mapper)
        let original = try XCTUnwrap(tapped.targetRect)
        let canvas = AnnotatedCanvasView(viewModel: vm)
        canvas.beginAnnotationGrab(tapped.id, multiSelect: false)

        canvas.moveGrabbedAnnotation(tapped.id, from: original, viewTranslation: .zero, mapper: mapper, rectRole: .target)
        canvas.finishAnnotationGrab(isTap: true)

        XCTAssertEqual(vm.project.annotations.first { $0.id == tapped.id }?.targetRect, original)
        XCTAssertTrue(vm.activeSnapGuides.isEmpty)
    }

    /// トラックパッドのクリックで 1pt 未満揺れても、タップ扱いの範囲では吸着させない。
    /// 旧実装は 0.5pt の揺れで 2pt 離れた注釈の左端へ吸着し、選択しただけで位置が変わった。
    func testClickWithJitterDoesNotSnapOrMoveAnnotation() throws {
        let vm = ProjectViewModel(project: .empty(mode: .single))
        let mapper = CoordinateMapper()
        let tapped = try XCTUnwrap(vm.addRectangleAnnotation(viewRect: CGRect(x: 102, y: 20, width: 50, height: 50), mapper: mapper))
        _ = vm.addRectangleAnnotation(viewRect: CGRect(x: 100, y: 200, width: 50, height: 50), mapper: mapper)
        let original = try XCTUnwrap(tapped.targetRect)
        let canvas = AnnotatedCanvasView(viewModel: vm)
        canvas.beginAnnotationGrab(tapped.id, multiSelect: false)

        canvas.moveGrabbedAnnotation(
            tapped.id, from: original, viewTranslation: CGSize(width: 0.5, height: 0.5),
            mapper: mapper, rectRole: .target
        )
        canvas.finishAnnotationGrab(isTap: true)

        XCTAssertEqual(vm.project.annotations.first { $0.id == tapped.id }?.targetRect, original)
        XCTAssertTrue(vm.activeSnapGuides.isEmpty)
    }

    /// タップ範囲を出てから戻した場合は、吸着先ではなく元の位置へ戻る。
    func testDragBackWithinTapRangeRestoresOriginalPosition() throws {
        let vm = ProjectViewModel(project: .empty(mode: .single))
        let mapper = CoordinateMapper()
        let dragged = try XCTUnwrap(vm.addRectangleAnnotation(viewRect: CGRect(x: 102, y: 20, width: 50, height: 50), mapper: mapper))
        _ = vm.addRectangleAnnotation(viewRect: CGRect(x: 100, y: 200, width: 50, height: 50), mapper: mapper)
        let original = try XCTUnwrap(dragged.targetRect)
        let canvas = AnnotatedCanvasView(viewModel: vm)
        canvas.beginAnnotationGrab(dragged.id, multiSelect: false)

        canvas.moveGrabbedAnnotation(
            dragged.id, from: original, viewTranslation: CGSize(width: 20, height: 0),
            mapper: mapper, rectRole: .target
        )
        canvas.moveGrabbedAnnotation(
            dragged.id, from: original, viewTranslation: CGSize(width: 1, height: 0),
            mapper: mapper, rectRole: .target
        )

        XCTAssertEqual(vm.project.annotations.first { $0.id == dragged.id }?.targetRect, original)
    }

    // MARK: - variants panels share the grab-move rules

    private func variantRect(_ vm: ProjectViewModel, _ id: Annotation.ID, _ key: String) -> RectValue? {
        vm.project.annotations.first { $0.id == id }?.variantRects?.first { $0.variantKey == key }?.rect
    }

    /// variants パネルでもクリック中の揺れ（タップ判定内）では矩形を動かさない。
    /// 旧実装はイベント差分をそのまま加算し、選択しただけで位置が変わった。
    func testVariantClickWithJitterDoesNotMoveRect() throws {
        let vm = ProjectViewModel(project: .empty(mode: .variants))
        let mapper = CoordinateMapper()
        let tapped = try XCTUnwrap(vm.addVariantRectAnnotation(
            viewRect: CGRect(x: 100, y: 20, width: 50, height: 50), variantKey: "v1", mapper: mapper))
        let original = try XCTUnwrap(variantRect(vm, tapped.id, "v1"))
        let canvas = AnnotatedCanvasView(viewModel: vm)
        canvas.beginAnnotationGrab(tapped.id, multiSelect: false)

        for jitter in [CGSize(width: 1, height: 1), CGSize(width: 2, height: 0), CGSize(width: 1.5, height: 1.5)] {
            canvas.moveGrabbedAnnotation(
                tapped.id, from: original, viewTranslation: jitter,
                mapper: mapper, rectRole: .variant(key: "v1"), enableSnap: false
            )
        }
        canvas.finishAnnotationGrab(isTap: true)

        XCTAssertEqual(variantRect(vm, tapped.id, "v1"), original)
    }

    /// variants パネルの掴み移動は累積移動量から位置を決め、選択中の注釈のこのパネルの矩形を
    /// まとめて動かす。他パネルの矩形とスナップ吸着には影響しない。
    func testVariantDragMovesSelectedRectsOnThatPanelWithoutSnapping() throws {
        let vm = ProjectViewModel(project: .empty(mode: .variants))
        let mapper = CoordinateMapper()
        let first = try XCTUnwrap(vm.addVariantRectAnnotation(
            viewRect: CGRect(x: 102, y: 20, width: 50, height: 50), variantKey: "v1", mapper: mapper))
        vm.addOrUpdateVariantRect(
            annotationID: first.id, variantKey: "v2",
            viewRect: CGRect(x: 300, y: 300, width: 40, height: 40), mapper: mapper)
        let second = try XCTUnwrap(vm.addVariantRectAnnotation(
            viewRect: CGRect(x: 100, y: 200, width: 50, height: 50), variantKey: "v1", mapper: mapper))
        vm.selectAnnotation(first.id, multiSelect: true)
        let original = try XCTUnwrap(variantRect(vm, second.id, "v1"))
        let firstOriginal = try XCTUnwrap(variantRect(vm, first.id, "v1"))
        let canvas = AnnotatedCanvasView(viewModel: vm)
        canvas.beginAnnotationGrab(second.id, multiSelect: false)

        for distance in 1...10 {
            canvas.moveGrabbedAnnotation(
                second.id, from: original,
                viewTranslation: CGSize(width: CGFloat(distance), height: 0),
                mapper: mapper, rectRole: .variant(key: "v1"), enableSnap: false
            )
        }
        canvas.finishAnnotationGrab(isTap: false)

        XCTAssertEqual(variantRect(vm, second.id, "v1")?.x ?? 0, original.x + 10, accuracy: 0.001)
        XCTAssertEqual(variantRect(vm, first.id, "v1")?.x ?? 0, firstOriginal.x + 10, accuracy: 0.001)
        XCTAssertEqual(variantRect(vm, first.id, "v2"), RectValue(x: 300, y: 300, width: 40, height: 40))
        XCTAssertTrue(vm.activeSnapGuides.isEmpty)
    }
}
