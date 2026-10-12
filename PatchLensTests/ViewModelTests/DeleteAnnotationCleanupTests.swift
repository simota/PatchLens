import XCTest
import CoreGraphics
@testable import PatchLens

/// `deleteAnnotation` が従属データ（ZoomInset / verdict / relation）のダングリング参照を残さないことの
/// 回帰テスト。注釈 ID は単調増加カウンタで採番され再利用されないが、削除注釈を指す従属データは
/// ダングリングとして残すべきでないため掃除する。
final class DeleteAnnotationCleanupTests: XCTestCase {

    @MainActor
    private func makeVMWithAnnotation() throws -> (ProjectViewModel, Annotation.ID) {
        let vm = ProjectViewModel()
        vm.newProject(mode: .single)
        vm.project.images = [
            ImageAsset(id: "src", role: .source, path: "/dev/null/src.png",
                       width: 100, height: 100, scale: 1, alignmentOffset: nil)
        ]
        let mapper = CoordinateMapper(viewOrigin: .zero, zoom: 1.0, imageScale: 1.0)
        let ann = try XCTUnwrap(vm.addRectangleAnnotation(
            viewRect: CGRect(x: 10, y: 10, width: 40, height: 20), mapper: mapper))
        return (vm, ann.id)
    }

    /// 注釈削除で、その注釈を指す ZoomInset と verdict が一緒に取り除かれる。
    @MainActor
    func testDeleteRemovesDanglingZoomInsetAndVerdict() throws {
        let (vm, id) = try makeVMWithAnnotation()
        vm.project.zoomInsets = [
            ZoomInset(id: "Z1", annotationId: id, title: "zoom",
                      beforeCropRect: nil, afterCropRect: nil, variantCropRects: nil,
                      magnification: 2.0, caption: nil)
        ]
        vm.project.verdicts = [
            ConformanceVerdict(annotationID: id, verdict: .satisfied,
                               changedPixelRatio: 0.1, source: .auto)
        ]

        vm.deleteAnnotation(id: id)

        XCTAssertTrue(vm.project.zoomInsets.isEmpty, "ZoomInset referencing the deleted annotation must be removed")
        XCTAssertTrue(vm.project.verdicts.isEmpty, "verdict referencing the deleted annotation must be removed")
    }

    /// 関係ない別注釈を指す従属データは残す（過剰削除防止）。
    @MainActor
    func testDeleteKeepsUnrelatedDependents() throws {
        let (vm, id) = try makeVMWithAnnotation()
        vm.project.zoomInsets = [
            ZoomInset(id: "Z9", annotationId: "A999", title: "other",
                      beforeCropRect: nil, afterCropRect: nil, variantCropRects: nil,
                      magnification: 2.0, caption: nil)
        ]
        vm.deleteAnnotation(id: id)
        XCTAssertEqual(vm.project.zoomInsets.count, 1, "ZoomInset for a different annotation must be kept")
    }

    /// 注釈削除で、Design Directive の excludes からもその ID が取り除かれる。
    /// 残すと instructions.md / annotations.json に存在しない ID が出力される。
    @MainActor
    func testDeleteRemovesIDFromDirectiveExcludes() throws {
        let (vm, id) = try makeVMWithAnnotation()
        vm.project.directives = [
            ProjectDirective(id: "D1", type: .modernize, excludes: [id, "A999"])
        ]

        vm.deleteAnnotation(id: id)

        XCTAssertEqual(vm.project.directives[0].excludes, ["A999"],
                       "deleted annotation ID must be scrubbed from directive excludes; unrelated IDs kept")
    }

    /// Accept で昇格した注釈を削除すると、昇格元の .confirmed DiffGroup が候補へ戻る。
    /// 戻さないと carryOverDiffStatuses が confirmed を再検出後も引き継ぎ、候補が二度と復活しない。
    @MainActor
    func testDeletePromotedAnnotation_RevertsConfirmedDiffGroupToCandidate() throws {
        let vm = ProjectViewModel()
        vm.project = ProjectDocument.empty(mode: .beforeAfter)
        let group = DiffGroup(
            id: "G1", status: .candidate,
            beforeRect: RectValue(x: 10, y: 10, width: 30, height: 20),
            afterRect: RectValue(x: 12, y: 10, width: 30, height: 20),
            diffPixels: 100, classification: "changed", confidence: 0.9
        )
        vm.project.diffGroups = [group]
        let promoted = try XCTUnwrap(vm.acceptDiffGroup(group))
        XCTAssertEqual(vm.project.diffGroups[0].status, .confirmed, "Accept で confirmed になる")

        vm.deleteAnnotation(id: promoted.id)

        XCTAssertEqual(vm.project.diffGroups[0].status, .candidate,
                       "昇格注釈の削除で元 DiffGroup が候補に復活し、再 Accept できる")
    }

    /// UX-4: 削除すると lastDeletedAnnotationLabel に表示ラベル（"A1" 形式）がセットされる。
    /// トースト表示側（EditorView）はこのラベルを onChange で拾う。
    @MainActor
    func testDeleteSetsLastDeletedAnnotationLabel() throws {
        let (vm, id) = try makeVMWithAnnotation()
        XCTAssertNil(vm.lastDeletedAnnotationLabel, "削除前は未設定")

        vm.deleteAnnotation(id: id)

        XCTAssertEqual(vm.lastDeletedAnnotationLabel, "A1",
                       "削除直後、削除前のインデックス由来ラベルがセットされる")
    }

    /// 存在しない ID を渡しても（no-op 削除）トーストラベルは更新されない。
    @MainActor
    func testDeleteUnknownID_DoesNotSetLastDeletedAnnotationLabel() throws {
        let (vm, _) = try makeVMWithAnnotation()
        vm.deleteAnnotation(id: "does-not-exist")
        XCTAssertNil(vm.lastDeletedAnnotationLabel, "存在しない ID の削除はトーストを出さない")
    }

    /// rect が一致しない .confirmed DiffGroup は戻さない（保守的な完全一致のみ）。
    @MainActor
    func testDeleteUnrelatedAnnotation_KeepsConfirmedDiffGroup() {
        let vm = ProjectViewModel()
        vm.project = ProjectDocument.empty(mode: .beforeAfter)
        let group = DiffGroup(
            id: "G1", status: .confirmed,
            beforeRect: RectValue(x: 10, y: 10, width: 30, height: 20),
            afterRect: RectValue(x: 12, y: 10, width: 30, height: 20),
            diffPixels: 100, classification: "changed", confidence: 0.9
        )
        vm.project.diffGroups = [group]
        let annotation = Annotation(
            id: "A1", type: .layout, mode: .beforeAfter,
            targetRect: nil,
            beforeRect: RectValue(x: 99, y: 99, width: 30, height: 20),
            afterRect: RectValue(x: 99, y: 99, width: 30, height: 20),
            callout: nil, instruction: "", before: nil, after: nil,
            priority: .medium, classification: nil, doNotChange: false,
            tags: [], status: .candidate
        )
        vm.project.annotations.append(annotation)

        vm.deleteAnnotation(id: "A1")

        XCTAssertEqual(vm.project.diffGroups[0].status, .confirmed,
                       "rect 不一致の confirmed DiffGroup は据え置く")
    }
}
