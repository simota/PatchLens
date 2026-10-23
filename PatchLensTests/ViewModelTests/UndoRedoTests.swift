import XCTest
import CoreGraphics
import ImageIO
@testable import PatchLens

/// Undo/Redo（スナップショット式・ドキュメント編集のみ）の回帰テスト。
/// UndoHistory の純粋ロジックと、ProjectViewModel への統合（commit→undo→redo、ファイル境界、
/// 画像取り込みの除外）を決定的に検証する（debounce には依存せず commitUndoCheckpoint を直接呼ぶ）。
final class UndoRedoTests: XCTestCase {

    // MARK: - UndoHistory（純粋ロジック）

    func testCommitPushesEntryAndUndoRedoRoundTrips() {
        let history = UndoHistory(initial: 0)
        XCTAssertFalse(history.canUndo)

        XCTAssertTrue(history.commit(1))
        XCTAssertTrue(history.canUndo)
        XCTAssertFalse(history.canRedo)

        XCTAssertEqual(history.undo(current: 1), 0)
        XCTAssertFalse(history.canUndo)
        XCTAssertTrue(history.canRedo)

        XCTAssertEqual(history.redo(current: 0), 1)
        XCTAssertTrue(history.canUndo)
        XCTAssertFalse(history.canRedo)
    }

    func testCommitWithoutChangeIsNoOp() {
        let history = UndoHistory(initial: 7)
        XCTAssertFalse(history.commit(7))
        XCTAssertFalse(history.canUndo)
    }

    func testNewCommitClearsRedo() {
        let history = UndoHistory(initial: 0)
        history.commit(1)
        _ = history.undo(current: 1)      // baseline=0, redo=[1]
        XCTAssertTrue(history.canRedo)
        history.commit(2)                 // 新規編集 → redo 破棄
        XCTAssertFalse(history.canRedo)
        XCTAssertEqual(history.undo(current: 2), 0)
    }

    func testSuppressDoesNotRecordButFoldsBaseline() {
        let history = UndoHistory(initial: 0)
        history.beginSuppress()
        XCTAssertFalse(history.commit(5))   // 取り込み中の中間状態
        history.endSuppress(folding: 9)     // 最終状態 9 を baseline へ折り込み
        XCTAssertFalse(history.canUndo, "サプレス区間は履歴に残らない")
        // サプレス後の通常編集は baseline(9) からの差分として記録される。
        XCTAssertTrue(history.commit(10))
        XCTAssertEqual(history.undo(current: 10), 9)
    }

    func testResetClearsHistory() {
        let history = UndoHistory(initial: 0)
        history.commit(1)
        history.commit(2)
        XCTAssertTrue(history.canUndo)
        history.reset(to: 100)
        XCTAssertFalse(history.canUndo)
        XCTAssertFalse(history.canRedo)
        XCTAssertFalse(history.commit(100))   // baseline は 100
        XCTAssertTrue(history.commit(101))
    }

    func testLimitDropsOldestEntries() {
        let history = UndoHistory(initial: 0, limit: 2)
        history.commit(1)   // undo:[0]
        history.commit(2)   // undo:[0,1]
        history.commit(3)   // undo:[1,2]（0 が落ちる）
        XCTAssertEqual(history.undo(current: 3), 2)
        XCTAssertEqual(history.undo(current: 2), 1)
        XCTAssertFalse(history.canUndo)       // 0 は破棄済み
    }

    // MARK: - ProjectViewModel 統合

    @MainActor
    func testViewModelUndoRedoForAnnotationEdit() {
        let vm = ProjectViewModel()
        vm.newProject(mode: .single)
        XCTAssertFalse(vm.canUndo)

        // 編集（注釈追加）→ checkpoint（debounce 相当）
        _ = vm.addPinAnnotation(atViewPoint: CGPoint(x: 10, y: 10), mapper: CoordinateMapper())
        vm.commitUndoCheckpoint()
        XCTAssertTrue(vm.canUndo)
        XCTAssertEqual(vm.project.annotations.count, 1)

        vm.undo()
        XCTAssertEqual(vm.project.annotations.count, 0, "Undo で注釈が消える")
        XCTAssertTrue(vm.canRedo)

        vm.redo()
        XCTAssertEqual(vm.project.annotations.count, 1, "Redo で注釈が戻る")
    }

    /// 画像取り込みは Undo 対象外（履歴に残らない）。
    @MainActor
    func testImageImportIsNotUndoable() async throws {
        let vm = ProjectViewModel()
        vm.newProject(mode: .single)

        let url = try makeFixturePNG()
        try await vm.loadImage(at: url, as: .source)
        vm.commitUndoCheckpoint()
        XCTAssertFalse(vm.canUndo, "画像取り込みは Undo 対象外")
        XCTAssertEqual(vm.project.images.count, 1)
    }

    /// 別ドキュメントを開くと履歴は破棄される（ファイル境界）。
    @MainActor
    func testNewProjectResetsHistory() {
        let vm = ProjectViewModel()
        vm.newProject(mode: .single)
        _ = vm.addPinAnnotation(atViewPoint: CGPoint(x: 5, y: 5), mapper: CoordinateMapper())
        vm.commitUndoCheckpoint()
        XCTAssertTrue(vm.canUndo)

        vm.newProject(mode: .single)
        XCTAssertFalse(vm.canUndo, "新規ドキュメントで履歴が破棄される")
    }

    /// debounce 前の編集（ドラッグ直後など）と削除は別の Undo ステップになる。
    /// 1 回目の Undo で削除だけが戻り、編集後の位置に注釈が復元される。
    @MainActor
    func testDeleteRightAfterEditKeepsEditAsSeparateUndoStep() throws {
        let vm = ProjectViewModel()
        vm.newProject(mode: .single)
        let created = try XCTUnwrap(vm.addPinAnnotation(atViewPoint: CGPoint(x: 40, y: 40), mapper: CoordinateMapper()))
        vm.commitUndoCheckpoint()
        let originalRect = try XCTUnwrap(created.targetRect)

        // ドラッグ相当の移動を、debounce の確定前のまま削除する。
        vm.project.annotations[0].targetRect?.x += 30
        let movedRect = try XCTUnwrap(vm.project.annotations[0].targetRect)
        vm.selectedAnnotationIDs = [created.id]
        vm.selectedAnnotationID = created.id
        vm.deleteSelectedAnnotations()
        XCTAssertTrue(vm.project.annotations.isEmpty)

        vm.undo()
        XCTAssertEqual(vm.project.annotations.first?.targetRect, movedRect, "1 回目の Undo は削除だけを戻す")
        vm.undo()
        XCTAssertEqual(vm.project.annotations.first?.targetRect, originalRect, "2 回目の Undo で移動が戻る")
    }

    /// 単一選択（selectedAnnotationIDs が空）でも同じ規則で削除する。
    @MainActor
    func testDeletingSingleSelectionRightAfterEditKeepsEditAsSeparateUndoStep() throws {
        let vm = ProjectViewModel()
        vm.newProject(mode: .single)
        let created = try XCTUnwrap(vm.addPinAnnotation(atViewPoint: CGPoint(x: 40, y: 40), mapper: CoordinateMapper()))
        vm.commitUndoCheckpoint()

        vm.project.annotations[0].targetRect?.y += 25
        let movedRect = try XCTUnwrap(vm.project.annotations[0].targetRect)
        // selectedAnnotationID の didSet は集合も同調させるため、集合を後から空にして単一経路を通す。
        vm.selectedAnnotationID = created.id
        vm.selectedAnnotationIDs = []
        vm.deleteSelectedAnnotations()
        XCTAssertTrue(vm.project.annotations.isEmpty)

        vm.undo()
        XCTAssertEqual(vm.project.annotations.first?.targetRect, movedRect)
    }

    /// Inspector のゴミ箱（選択と無関係な単体削除）も直前の編集とは別ステップになる。
    @MainActor
    func testInspectorDeleteRightAfterEditKeepsEditAsSeparateUndoStep() throws {
        let vm = ProjectViewModel()
        vm.newProject(mode: .single)
        let created = try XCTUnwrap(vm.addPinAnnotation(atViewPoint: CGPoint(x: 40, y: 40), mapper: CoordinateMapper()))
        vm.commitUndoCheckpoint()

        vm.project.annotations[0].targetRect?.x -= 12
        let movedRect = try XCTUnwrap(vm.project.annotations[0].targetRect)
        vm.deleteAnnotationAsUndoStep(id: created.id)
        XCTAssertTrue(vm.project.annotations.isEmpty)

        vm.undo()
        XCTAssertEqual(vm.project.annotations.first?.targetRect, movedRect)
    }

    private func makeFixturePNG(width: Int = 16, height: Int = 16) throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("patchlens-undo-tests", isDirectory: true)
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let url = dir.appendingPathComponent("shot.png")
        let ctx = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                            bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.setFillColor(CGColor(red: 0.4, green: 0.4, blue: 0.4, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
        let image = ctx.makeImage()!
        let dest = CGImageDestinationCreateWithURL(url as CFURL, "public.png" as CFString, 1, nil)!
        CGImageDestinationAddImage(dest, image, nil)
        XCTAssertTrue(CGImageDestinationFinalize(dest))
        return url
    }
}
