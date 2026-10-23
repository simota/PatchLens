import XCTest
import CoreGraphics
@testable import PatchLens

/// moveAnnotation のビュー座標デルタ → 画像座標変換テスト（docs/spec/07 / 10）。
final class MoveAnnotationTests: XCTestCase {

    // MARK: - identity mapper

    /// zoom=1 では view delta = image delta。
    @MainActor
    func testMoveAnnotation_IdentityMapper_DeltaPreserved() throws {
        let vm = ProjectViewModel()
        let mapper = CoordinateMapper(viewOrigin: .zero, zoom: 1.0, imageScale: 1.0)
        let annotation = try XCTUnwrap(vm.addPinAnnotation(atViewPoint: CGPoint(x: 100, y: 200), mapper: mapper))
        let originalX = annotation.targetRect!.x
        let originalY = annotation.targetRect!.y

        vm.moveAnnotation(
            id: annotation.id,
            viewTranslation: CGSize(width: 20, height: 30),
            mapper: mapper
        )

        let moved = vm.project.annotations.first { $0.id == annotation.id }
        XCTAssertEqual(moved?.targetRect?.x ?? -1, originalX + 20, accuracy: 0.001)
        XCTAssertEqual(moved?.targetRect?.y ?? -1, originalY + 30, accuracy: 0.001)
    }

    // MARK: - zoom=2 mapper

    /// zoom=2 では view delta 20pt → image delta 10px。
    @MainActor
    func testMoveAnnotation_ZoomMapper_DeltaScaledDown() throws {
        let vm = ProjectViewModel()
        let mapper = CoordinateMapper(viewOrigin: .zero, zoom: 2.0, imageScale: 1.0)
        let annotation = try XCTUnwrap(vm.addPinAnnotation(atViewPoint: CGPoint(x: 100, y: 200), mapper: mapper))
        let originalX = annotation.targetRect!.x
        let originalY = annotation.targetRect!.y

        vm.moveAnnotation(
            id: annotation.id,
            viewTranslation: CGSize(width: 20, height: 40),
            mapper: mapper
        )

        let moved = vm.project.annotations.first { $0.id == annotation.id }
        XCTAssertEqual(moved?.targetRect?.x ?? -1, originalX + 10, accuracy: 0.001)
        XCTAssertEqual(moved?.targetRect?.y ?? -1, originalY + 20, accuracy: 0.001)
    }

    // MARK: - pan offset does NOT affect delta

    /// viewOrigin が pan されていても delta 変換に影響しないこと。
    @MainActor
    func testMoveAnnotation_PanOffset_DoesNotAffectDelta() throws {
        let vm = ProjectViewModel()
        let mapperNoPan = CoordinateMapper(viewOrigin: .zero, zoom: 1.0, imageScale: 1.0)
        let mapperWithPan = CoordinateMapper(viewOrigin: CGPoint(x: 500, y: 500), zoom: 1.0, imageScale: 1.0)

        // 同じ viewTranslation でも同じ image delta になる
        let a1 = try XCTUnwrap(vm.addPinAnnotation(atViewPoint: CGPoint(x: 50, y: 50), mapper: mapperNoPan))
        let a2 = try XCTUnwrap(vm.addPinAnnotation(atViewPoint: CGPoint(x: 550, y: 550), mapper: mapperWithPan))

        let before1 = vm.project.annotations.first { $0.id == a1.id }!.targetRect!
        let before2 = vm.project.annotations.first { $0.id == a2.id }!.targetRect!

        vm.moveAnnotation(id: a1.id, viewTranslation: CGSize(width: 10, height: 20), mapper: mapperNoPan)
        vm.moveAnnotation(id: a2.id, viewTranslation: CGSize(width: 10, height: 20), mapper: mapperWithPan)

        let after1 = vm.project.annotations.first { $0.id == a1.id }!.targetRect!
        let after2 = vm.project.annotations.first { $0.id == a2.id }!.targetRect!

        XCTAssertEqual(after1.x - before1.x, after2.x - before2.x, accuracy: 0.001)
        XCTAssertEqual(after1.y - before1.y, after2.y - before2.y, accuracy: 0.001)
    }

    // MARK: - beforeRect / afterRect はパネル単位で独立に移動する

    /// beforeAfter の rect 移動は掴んだパネル（rectRole）の rect だけが動き、もう片方は不変。
    /// パネルごとに画像サイズ＝座標系が異なるため、片パネルの delta を両 rect に適用しない
    /// （docs/spec/06 のパネル座標系独立）。
    @MainActor
    func testMoveAnnotation_BeforeAfterRects_MovesOnlyGrabbedPanelRect() {
        let vm = ProjectViewModel()
        let mapper = CoordinateMapper(viewOrigin: .zero, zoom: 1.0, imageScale: 1.0)
        let beforeRect = RectValue(x: 10, y: 20, width: 50, height: 50)
        let afterRect = RectValue(x: 100, y: 200, width: 50, height: 50)
        let annotation = Annotation(
            id: "A1",
            type: .layout,
            mode: .beforeAfter,
            targetRect: nil,
            beforeRect: beforeRect,
            afterRect: afterRect,
            callout: nil,
            instruction: "",
            before: nil,
            after: nil,
            priority: .medium,
            classification: nil,
            doNotChange: false,
            tags: [],
            status: .candidate
        )
        vm.project.annotations.append(annotation)

        // before パネルで掴んだドラッグ: beforeRect だけ動く。
        vm.moveAnnotation(
            id: "A1",
            viewTranslation: CGSize(width: 30, height: 15),
            mapper: mapper,
            rectRole: .before
        )

        var moved = vm.project.annotations.first { $0.id == "A1" }
        XCTAssertEqual(moved?.beforeRect?.x ?? -1, beforeRect.x + 30, accuracy: 0.001)
        XCTAssertEqual(moved?.beforeRect?.y ?? -1, beforeRect.y + 15, accuracy: 0.001)
        XCTAssertEqual(moved?.afterRect?.x ?? -1, afterRect.x, accuracy: 0.001, "after は不変")
        XCTAssertEqual(moved?.afterRect?.y ?? -1, afterRect.y, accuracy: 0.001, "after は不変")

        // after パネルで掴んだドラッグ: afterRect だけ動く。
        vm.moveAnnotation(
            id: "A1",
            viewTranslation: CGSize(width: -10, height: 5),
            mapper: mapper,
            rectRole: .after
        )

        moved = vm.project.annotations.first { $0.id == "A1" }
        XCTAssertEqual(moved?.beforeRect?.x ?? -1, beforeRect.x + 30, accuracy: 0.001, "before は不変")
        XCTAssertEqual(moved?.afterRect?.x ?? -1, afterRect.x - 10, accuracy: 0.001)
        XCTAssertEqual(moved?.afterRect?.y ?? -1, afterRect.y + 5, accuracy: 0.001)
    }

    // MARK: - Move tool: addMoveAnnotation (docs/spec/07)

    /// move ツールのドラッグで source/destination/delta が画像座標で設定される。
    @MainActor
    func testAddMoveAnnotation_SetsSourceDestinationDelta() {
        let vm = ProjectViewModel()
        let mapper = CoordinateMapper(viewOrigin: .zero, zoom: 1.0, imageScale: 1.0)
        let move = vm.addMoveAnnotation(from: CGPoint(x: 100, y: 100), to: CGPoint(x: 300, y: 160), mapper: mapper)!

        XCTAssertEqual(move.type, .move)
        let source = move.targetRect!
        let dest = move.destinationRect!
        // 同寸（move は寸法不変）
        XCTAssertEqual(source.width, dest.width, accuracy: 0.001)
        XCTAssertEqual(source.height, dest.height, accuracy: 0.001)
        // 中心差分 = delta
        XCTAssertEqual(move.moveDelta?.dx ?? 0, 200, accuracy: 0.001)
        XCTAssertEqual(move.moveDelta?.dy ?? 0, 60, accuracy: 0.001)
    }

    /// beforeAfter では、ドラッグしたパネル役割の rect を移動元として move 注釈を作る。
    @MainActor
    func testAddMoveAnnotation_BeforeAfterMode_StoresSourceInPanelRole() {
        let vm = ProjectViewModel()
        vm.project = ProjectDocument.empty(mode: .beforeAfter)
        let mapper = CoordinateMapper(viewOrigin: .zero, zoom: 1.0, imageScale: 1.0)

        let move = vm.addMoveAnnotation(
            from: CGPoint(x: 100, y: 100),
            to: CGPoint(x: 300, y: 160),
            mapper: mapper,
            rectRole: .after
        )

        XCTAssertEqual(move?.type, .move)
        XCTAssertNil(move?.targetRect)
        XCTAssertNil(move?.beforeRect)
        XCTAssertEqual(move?.afterRect, RectValue(x: 76, y: 84, width: 48, height: 32))
        XCTAssertEqual(move?.destinationRect, RectValue(x: 276, y: 144, width: 48, height: 32))
        XCTAssertEqual(move?.moveDelta?.dx ?? 0, 200, accuracy: 0.001)
        XCTAssertEqual(move?.moveDelta?.dy ?? 0, 60, accuracy: 0.001)
    }

    /// setMoveDestination は beforeAfter の指定パネル rect を移動元として既存注釈を move 化する。
    @MainActor
    func testSetMoveDestination_BeforeAfterMode_ConvertsPanelRectToMove() {
        let vm = ProjectViewModel()
        vm.project = ProjectDocument.empty(mode: .beforeAfter)
        let annotation = Annotation(
            id: "A1", type: .layout, mode: .beforeAfter,
            targetRect: nil,
            beforeRect: RectValue(x: 10, y: 10, width: 40, height: 20),
            afterRect: nil, callout: nil,
            instruction: "", before: nil, after: nil,
            priority: .medium, classification: nil, doNotChange: false,
            tags: [], status: .candidate
        )
        vm.project.annotations.append(annotation)
        let mapper = CoordinateMapper(viewOrigin: .zero, zoom: 1.0, imageScale: 1.0)

        vm.setMoveDestination(toViewPoint: CGPoint(x: 250, y: 100), for: "A1", mapper: mapper, rectRole: .before)

        let moved = vm.project.annotations.first { $0.id == "A1" }!
        XCTAssertEqual(moved.type, .move)
        XCTAssertEqual(moved.beforeRect, annotation.beforeRect)
        XCTAssertEqual(moved.destinationRect, RectValue(x: 230, y: 90, width: 40, height: 20))
        XCTAssertEqual(moved.moveDelta?.dx ?? 0, 220, accuracy: 0.001)
        XCTAssertEqual(moved.moveDelta?.dy ?? 0, 80, accuracy: 0.001)
    }

    // MARK: - Move tool: setMoveDestination converts existing annotation

    @MainActor
    func testSetMoveDestination_ConvertsAnnotationToMove() throws {
        let vm = ProjectViewModel()
        let mapper = CoordinateMapper(viewOrigin: .zero, zoom: 1.0, imageScale: 1.0)
        let pin = try XCTUnwrap(vm.addPinAnnotation(atViewPoint: CGPoint(x: 100, y: 100), mapper: mapper))
        let source = pin.targetRect!

        vm.setMoveDestination(toViewPoint: CGPoint(x: 250, y: 100), for: pin.id, mapper: mapper)

        let moved = vm.project.annotations.first { $0.id == pin.id }!
        XCTAssertEqual(moved.type, .move)
        XCTAssertNotNil(moved.destinationRect)
        // 移動元(targetRect)は不変、移動先は同寸
        XCTAssertEqual(moved.targetRect, source)
        XCTAssertEqual(moved.destinationRect?.width ?? 0, source.width, accuracy: 0.001)
        XCTAssertEqual(moved.moveDelta?.dx ?? 0, 150, accuracy: 0.001)
        XCTAssertEqual(moved.moveDelta?.dy ?? 0, 0, accuracy: 0.001)
    }

    /// 移動先 ghost は rect 形状にしか描かれない。freehand を move 化すると、画像は変わらないまま
    /// Markdown / JSON だけが移動先付きの move を出力する。
    @MainActor
    func testSetMoveDestination_IgnoresNonRectShapes() throws {
        let vm = ProjectViewModel()
        let mapper = CoordinateMapper(viewOrigin: .zero, zoom: 1.0, imageScale: 1.0)
        let stroke = try XCTUnwrap(vm.addFreehandAnnotation(
            viewPoints: [CGPoint(x: 100, y: 100), CGPoint(x: 140, y: 120), CGPoint(x: 180, y: 160)],
            mapper: mapper
        ))

        vm.setMoveDestination(toViewPoint: CGPoint(x: 300, y: 300), for: stroke.id, mapper: mapper)

        XCTAssertEqual(vm.project.annotations.first { $0.id == stroke.id }, stroke)
    }

    @MainActor
    func testClearMoveDestination_RevertsToLayout() throws {
        let vm = ProjectViewModel()
        let mapper = CoordinateMapper(viewOrigin: .zero, zoom: 1.0, imageScale: 1.0)
        let pin = try XCTUnwrap(vm.addPinAnnotation(atViewPoint: CGPoint(x: 100, y: 100), mapper: mapper))
        vm.setMoveDestination(toViewPoint: CGPoint(x: 250, y: 100), for: pin.id, mapper: mapper)

        vm.clearMoveDestination(for: pin.id)

        let reverted = vm.project.annotations.first { $0.id == pin.id }!
        XCTAssertEqual(reverted.type, .layout)
        XCTAssertNil(reverted.destinationRect)
        XCTAssertNil(reverted.moveDelta)
    }

    /// move の移動元をドラッグすると、移動先固定のまま delta が再計算される。
    @MainActor
    func testMovingSourceRecomputesDelta() {
        let vm = ProjectViewModel()
        let mapper = CoordinateMapper(viewOrigin: .zero, zoom: 1.0, imageScale: 1.0)
        let move = vm.addMoveAnnotation(from: CGPoint(x: 100, y: 100), to: CGPoint(x: 300, y: 100), mapper: mapper)!
        XCTAssertEqual(move.moveDelta?.dx ?? 0, 200, accuracy: 0.001)

        // 移動元を +50 右へ → delta は 200-50=150 になる（移動先は固定）
        vm.moveAnnotation(id: move.id, viewTranslation: CGSize(width: 50, height: 0), mapper: mapper)

        let after = vm.project.annotations.first { $0.id == move.id }!
        XCTAssertEqual(after.moveDelta?.dx ?? 0, 150, accuracy: 0.001)
    }

    // MARK: - Pan tool

    /// pan ツールはドラッグ差分を panOffset に累積する（注釈は動かさない）。
    @MainActor
    func testPanCanvas_AccumulatesOffset() throws {
        let vm = ProjectViewModel()
        let mapper = CoordinateMapper(viewOrigin: .zero, zoom: 1.0, imageScale: 1.0)
        let pin = try XCTUnwrap(vm.addPinAnnotation(atViewPoint: CGPoint(x: 100, y: 100), mapper: mapper))
        let rectBefore = pin.targetRect!

        vm.panCanvas(by: CGSize(width: 30, height: -20))
        vm.panCanvas(by: CGSize(width: 5, height: 5))

        XCTAssertEqual(vm.canvasState.panOffset.width, 35, accuracy: 0.001)
        XCTAssertEqual(vm.canvasState.panOffset.height, -15, accuracy: 0.001)
        // 注釈の画像座標は pan の影響を受けない
        let after = vm.project.annotations.first { $0.id == pin.id }!.targetRect!
        XCTAssertEqual(after, rectBefore)
    }

    // MARK: - 存在しない ID は無視

    @MainActor
    func testMoveAnnotation_UnknownID_NoOp() {
        let vm = ProjectViewModel()
        let mapper = CoordinateMapper()
        // 注釈なしで呼んでも crash しない
        vm.moveAnnotation(id: "A99", viewTranslation: CGSize(width: 10, height: 10), mapper: mapper)
        XCTAssertTrue(vm.project.annotations.isEmpty)
    }
}
