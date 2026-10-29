import XCTest
import CoreGraphics
import ImageIO
@testable import PatchLens

/// 画像の取り込みと編集履歴、選択、ストロークの境界条件を検証する。
@MainActor
final class EditorStateRegressionTests: XCTestCase {
    /// single の作業（注釈・マスク）がある状態で 2 枚を開いても beforeAfter へ自動変換しない。
    /// 変換は Undo 履歴全体へ適用され、targetRect の注釈が before/after パネルで見えなくなる。
    func testBeforeAfterConversionIsBlockedOnlyWhenSingleProjectHasWork() throws {
        let vm = ProjectViewModel()
        XCTAssertNil(vm.beforeAfterConversionBlockMessage, "an empty single project may become before/after")

        _ = try XCTUnwrap(vm.addPinAnnotation(atViewPoint: CGPoint(x: 10, y: 10), mapper: CoordinateMapper()))
        XCTAssertNotNil(vm.beforeAfterConversionBlockMessage)

        vm.project.annotations = []
        vm.project.redactions = [Redaction(id: "M1", rect: RectValue(x: 0, y: 0, width: 10, height: 10),
                                           style: .blur, radius: 12)]
        XCTAssertNotNil(vm.beforeAfterConversionBlockMessage, "redactions are single-panel only")

        let beforeAfter = ProjectViewModel(project: .empty(mode: .beforeAfter))
        _ = beforeAfter.addRectangleAnnotation(
            viewRect: CGRect(x: 10, y: 10, width: 40, height: 40), mapper: CoordinateMapper(), rectRole: .before)
        XCTAssertNil(beforeAfter.beforeAfterConversionBlockMessage, "a before/after project is already in that mode")
    }

    /// 削除済みでも Undo で戻せる single の注釈があれば変換しない。変換は履歴全体へ適用されるため、
    /// Undo すると targetRect だけの注釈が before/after パネルに見えないまま復活してしまう。
    func testBeforeAfterConversionIsBlockedByWorkThatUndoCanRestore() async throws {
        let imageURL = try fixturePNG(width: 16)
        defer { removeFixtures(imageURL) }
        let vm = ProjectViewModel()
        let annotation = try XCTUnwrap(vm.addPinAnnotation(atViewPoint: CGPoint(x: 10, y: 10), mapper: CoordinateMapper()))
        vm.deleteAnnotationAsUndoStep(id: annotation.id)
        XCTAssertTrue(vm.project.annotations.isEmpty)
        XCTAssertNotNil(vm.beforeAfterConversionBlockMessage, "Undo can bring the deleted annotation back")

        // ドロップ / Open の事前確認を経ない取り込みも、履歴へ適用する前に拒否する。
        do {
            try await vm.loadImage(at: imageURL, as: .before)
            XCTFail("loading a before image must not convert a single project with undoable work")
        } catch PatchLensError.beforeAfterConversionBlocked {
        }
        XCTAssertEqual(vm.project.mode, .single)
        XCTAssertTrue(vm.project.images.isEmpty)

        vm.undo()
        XCTAssertEqual(vm.project.annotations.map(\.id), [annotation.id])
        XCTAssertEqual(vm.project.mode, .single, "the restored annotation stays in the mode that can show it")
    }

    /// before の画素寸法は beforeRect フォールバックを採点するかを決めるので、寸法が変わる差し替えでは
    /// 旧い判定を残さない（次ラウンドで satisfied が doNotChange へ昇格するのを防ぐ）。同寸なら残す。
    func testReplacingBeforeWithDifferentSizeClearsVerdicts() async throws {
        let before = try fixturePNG(width: 16)
        let sameSize = try fixturePNG(width: 16)
        let resized = try fixturePNG(width: 32)
        let after = try fixturePNG(width: 16)
        defer { removeFixtures(before, sameSize, resized, after) }
        let vm = ProjectViewModel(project: .empty(mode: .beforeAfter))
        try await vm.loadImage(at: before, as: .before)
        try await vm.loadImage(at: after, as: .after)
        let verdict = ConformanceVerdict(annotationID: "A1", verdict: .satisfied, changedPixelRatio: 0, source: .auto)

        vm.project.verdicts = [verdict]
        try await vm.loadImage(at: sameSize, as: .before)
        XCTAssertEqual(vm.project.verdicts, [verdict], "a same-sized before keeps the grading frame")

        try await vm.loadImage(at: resized, as: .before)
        XCTAssertTrue(vm.project.verdicts.isEmpty)
        vm.undo()
        XCTAssertTrue(vm.project.verdicts.isEmpty, "undo must not bring back a verdict graded against the old frame")
    }

    func testReplacingSourceDoesNotUndoWithEarlierAnnotationEdits() async throws {
        let first = try fixturePNG(width: 16)
        let replacement = try fixturePNG(width: 32)
        defer { removeFixtures(first, replacement) }
        let vm = ProjectViewModel()
        try await vm.loadImage(at: first)
        let annotation = try XCTUnwrap(vm.addPinAnnotation(atViewPoint: CGPoint(x: 10, y: 10), mapper: CoordinateMapper()))
        vm.commitUndoCheckpoint()
        try await vm.loadImage(at: replacement)

        vm.undo()
        XCTAssertTrue(vm.project.annotations.isEmpty)
        XCTAssertEqual(vm.project.images.first?.path, replacement.path)
        XCTAssertEqual(vm.image(for: .source)?.width, 32)
        vm.redo()
        XCTAssertEqual(vm.project.annotations.first?.id, annotation.id)
        XCTAssertEqual(vm.project.images.first?.path, replacement.path)
    }

    func testReimportingSamePathAdvancesImageImportGeneration() async throws {
        let imageURL = try fixturePNG(width: 16)
        defer { removeFixtures(imageURL) }
        let vm = ProjectViewModel()
        try await vm.loadImage(at: imageURL)
        let importedAsset = try XCTUnwrap(vm.project.images.first)
        let generation = vm.imageImportGeneration
        vm.updateTitle("Metadata edit")
        XCTAssertEqual(vm.imageImportGeneration, generation)

        try await vm.loadImage(at: imageURL)
        XCTAssertEqual(vm.project.images.first, importedAsset,
                       "同じパスの再取り込みでは画像メタデータだけで変更を検出できない")
        XCTAssertGreaterThan(vm.imageImportGeneration, generation)
    }

    func testReplacingBaselineInvalidatesVerdictsThroughoutUndoHistory() async throws {
        let imageURL = try fixturePNG(width: 16)
        defer { removeFixtures(imageURL) }
        let cases: [(ProjectMode, ImageAsset.Role)] = [(.single, .source), (.beforeAfter, .after)]
        for (mode, role) in cases {
            let vm = ProjectViewModel(project: .empty(mode: mode))
            vm.project.verdicts = [ConformanceVerdict(
                annotationID: "A1", verdict: .satisfied, changedPixelRatio: 0, source: .auto
            )]
            vm.commitUndoCheckpoint()
            vm.updateTitle("Edited title")
            vm.commitUndoCheckpoint()
            try await vm.loadImage(at: imageURL, as: role)
            XCTAssertTrue(vm.project.verdicts.isEmpty)
            vm.undo()
            XCTAssertTrue(vm.project.verdicts.isEmpty, "旧画像の評価は Undo でも復活させない")
        }
    }

    func testImportKeepsRedoAndPendingTextEdits() async throws {
        let imageURL = try fixturePNG(width: 16)
        defer { removeFixtures(imageURL) }
        let vm = ProjectViewModel()
        vm.updateTitle("Edited title")
        // debounce を待たず取り込んでも、タイトル編集は独立して Undo できる。
        try await vm.loadImage(at: imageURL)
        vm.undo()
        XCTAssertEqual(vm.project.title, "Untitled")
        XCTAssertEqual(vm.project.images.first?.path, imageURL.path)
        XCTAssertTrue(vm.canRedo)

        // Undo の直後に画像を取り込んでも、既存の Redo を捨てない。
        try await vm.loadImage(at: imageURL)
        XCTAssertTrue(vm.canRedo)
        vm.redo()
        XCTAssertEqual(vm.project.title, "Edited title")
        XCTAssertEqual(vm.project.images.first?.path, imageURL.path)
    }

    func testBeforeAfterImportKeepsModeWhenUndoingMetadata() async throws {
        let imageURL = try fixturePNG(width: 16)
        defer { removeFixtures(imageURL) }
        let vm = ProjectViewModel()
        vm.updateGoal("Change spacing")
        vm.commitUndoCheckpoint()
        try await vm.loadImage(at: imageURL, as: .before)
        vm.undo()
        XCTAssertEqual(vm.project.goal, "")
        XCTAssertEqual(vm.project.mode, .beforeAfter)
        XCTAssertEqual(vm.editorMode, .beforeAfter)
        XCTAssertEqual(vm.project.images.first?.role, .before)
    }

    func testReplacingVariantPreservesUndoableLabels() async throws {
        let first = try fixturePNG(width: 16)
        let replacement = try fixturePNG(width: 32)
        defer { removeFixtures(first, replacement) }
        let vm = ProjectViewModel(project: .empty(mode: .variants))
        try await vm.importImageAsNewVariant(at: first)
        let key = try XCTUnwrap(vm.variantAssets.first?.variant?.key)
        vm.updateVariantLabel("Web", forKey: key)
        vm.commitUndoCheckpoint()
        try await vm.replaceVariantImage(key: key, url: replacement)

        vm.undo()
        XCTAssertEqual(vm.variantAssets.first?.variant?.label, "Variant 1")
        XCTAssertEqual(vm.variantAssets.first?.path, replacement.path)
        XCTAssertEqual(vm.image(forVariantKey: key)?.width, 32)
        vm.redo()
        XCTAssertEqual(vm.variantAssets.first?.variant?.label, "Web")
        XCTAssertEqual(vm.variantAssets.first?.path, replacement.path)
    }

    func testNewVariantDoesNotReuseKeyStillReferencedByUndo() async throws {
        let imageURL = try fixturePNG(width: 16)
        defer { removeFixtures(imageURL) }
        let vm = ProjectViewModel(project: .empty(mode: .variants))
        try await vm.importImageAsNewVariant(at: imageURL)
        let deletedKey = try XCTUnwrap(vm.variantAssets.first?.variant?.key)
        vm.deleteVariant(key: deletedKey)
        vm.commitUndoCheckpoint()
        try await vm.importImageAsNewVariant(at: imageURL)
        let newKey = try XCTUnwrap(vm.variantAssets.first?.variant?.key)
        XCTAssertNotEqual(newKey, deletedKey)

        vm.undo()
        XCTAssertEqual(Set(vm.variantAssets.compactMap { $0.variant?.key }), [deletedKey, newKey])
        vm.redo()
        XCTAssertEqual(vm.variantAssets.compactMap { $0.variant?.key }, [newKey])
    }

    func testDeletingUnfocusedSelectionRemovesOnlyThatID() throws {
        let vm = ProjectViewModel()
        let first = try XCTUnwrap(vm.addPinAnnotation(atViewPoint: CGPoint(x: 10, y: 10), mapper: CoordinateMapper()))
        let second = try XCTUnwrap(vm.addPinAnnotation(atViewPoint: CGPoint(x: 80, y: 80), mapper: CoordinateMapper()))
        vm.selectAnnotation(first.id, multiSelect: true)
        vm.deleteAnnotation(id: second.id)
        XCTAssertEqual(vm.selectedAnnotationID, first.id)
        XCTAssertEqual(vm.selectedAnnotationIDs, [first.id])
    }

    func testDeletingFocusedSelectionKeepsOtherSelectedAnnotations() throws {
        let vm = ProjectViewModel()
        let first = try XCTUnwrap(vm.addPinAnnotation(atViewPoint: CGPoint(x: 10, y: 10), mapper: CoordinateMapper()))
        let second = try XCTUnwrap(vm.addPinAnnotation(atViewPoint: CGPoint(x: 80, y: 80), mapper: CoordinateMapper()))
        vm.selectAnnotation(first.id, multiSelect: true)
        vm.deleteAnnotation(id: first.id)
        XCTAssertEqual(vm.selectedAnnotationID, second.id)
        XCTAssertEqual(vm.selectedAnnotationIDs, [second.id])
    }

    func testUndoPrunesAllSelectionIDsAndPendingInstructionFocus() throws {
        let vm = ProjectViewModel()
        let first = try XCTUnwrap(vm.addRectangleAnnotation(viewRect: CGRect(x: 10, y: 10, width: 20, height: 20), mapper: CoordinateMapper()))
        vm.commitUndoCheckpoint()
        let second = try XCTUnwrap(vm.addRectangleAnnotation(viewRect: CGRect(x: 80, y: 80, width: 20, height: 20), mapper: CoordinateMapper()))
        vm.commitUndoCheckpoint()
        vm.selectAnnotation(first.id, multiSelect: true)
        XCTAssertEqual(vm.requestedInstructionFocusID, second.id)

        vm.undo()
        XCTAssertEqual(vm.selectedAnnotationID, first.id)
        XCTAssertEqual(vm.selectedAnnotationIDs, [first.id])
        XCTAssertNil(vm.requestedInstructionFocusID)
    }

    func testUndoRestoresEditorModeAlongWithDocumentMode() {
        let vm = ProjectViewModel()
        vm.project.mode = .variants
        vm.setEditorMode(.variants)
        vm.commitUndoCheckpoint()
        vm.undo()
        XCTAssertEqual(vm.project.mode, .single)
        XCTAssertEqual(vm.editorMode, .single)
        vm.redo()
        XCTAssertEqual(vm.project.mode, .variants)
        XCTAssertEqual(vm.editorMode, .variants)
    }

    func testModeSwitchCancelsPendingEndpointsForCompatibleTools() {
        let vm = ProjectViewModel()
        vm.selectTool(.correspondence)
        vm.pendingCorrespondenceReference = CorrespondenceEndpoint(
            imageRef: ImageRef(kind: .role, value: "source"),
            rect: RectValue(x: 10, y: 10, width: 20, height: 20)
        )
        vm.pendingRelationFromID = "A1"
        vm.setEditorMode(.variants)
        XCTAssertEqual(vm.canvasState.tool, .correspondence)
        XCTAssertNil(vm.pendingCorrespondenceReference)
        XCTAssertNil(vm.pendingRelationFromID)
    }

    func testVariantInstructionClearsObsoleteExclusionReason() throws {
        let vm = ProjectViewModel(project: .empty(mode: .variants))
        let annotation = try XCTUnwrap(vm.addVariantRectAnnotation(
            imageRect: RectValue(x: 0, y: 0, width: 20, height: 20), variantKey: "v1"
        ))
        vm.project.annotations[0].status = .ignored
        vm.project.annotations[0].exclusionReason = "Out of scope"
        vm.updateVariantInstruction("Increase spacing", variantKey: "v1", for: annotation.id)
        XCTAssertEqual(vm.project.annotations[0].status, .confirmed)
        XCTAssertNil(vm.project.annotations[0].exclusionReason)
    }

    func testFreehandSimplificationPreservesCollinearBacktracking() throws {
        let points = [PointValue(x: 0, y: 0), PointValue(x: 100, y: 0), PointValue(x: 1, y: 0)]
        XCTAssertEqual(ProjectViewModel.simplifyPath(points, epsilon: 2), points)
        let vm = ProjectViewModel()
        let annotation = try XCTUnwrap(vm.addFreehandAnnotation(
            viewPoints: points.map { CGPoint(x: $0.x, y: $0.y) }, mapper: CoordinateMapper()
        ))
        XCTAssertEqual(annotation.pathPoints, points)
        XCTAssertEqual(annotation.targetRect?.width, 100)
    }

    func testResizeBringsAnOutOfBoundsFixedCornerInsideImage() {
        let resized = ProjectViewModel.resizedRect(
            RectValue(x: -40, y: -20, width: 20, height: 10),
            dragging: .bottomRight,
            to: CGPoint(x: 60, y: 50),
            minimumSize: 8,
            bounds: CGRect(x: 0, y: 0, width: 200, height: 160)
        )
        XCTAssertEqual(resized, RectValue(x: 0, y: 0, width: 60, height: 50))
    }

    private func fixturePNG(width: Int) throws -> URL {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        // 同じベース名でも実体の異なる画像を正しく扱う。
        let url = directory.appendingPathComponent("shot.png")
        let context = try XCTUnwrap(CGContext(
            data: nil, width: width, height: 16, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        context.setFillColor(CGColor(gray: 0.5, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: 16))
        let image = try XCTUnwrap(context.makeImage())
        let destination = try XCTUnwrap(CGImageDestinationCreateWithURL(url as CFURL, "public.png" as CFString, 1, nil))
        CGImageDestinationAddImage(destination, image, nil)
        XCTAssertTrue(CGImageDestinationFinalize(destination))
        return url
    }

    private func removeFixtures(_ urls: URL...) {
        for url in urls { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
    }
}
