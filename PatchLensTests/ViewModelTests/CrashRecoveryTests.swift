import Foundation
import XCTest
@testable import PatchLens

/// 未保存作業の自動退避と復元の状態遷移。
/// debounce を待たず、購読が呼ぶ `updateRecoverySnapshot()` を直接呼んで決定的に検証する。
@MainActor
final class CrashRecoveryTests: XCTestCase {
    private let fileManager = FileManager.default
    private var tempRoot: URL!

    override func setUpWithError() throws {
        tempRoot = fileManager.temporaryDirectory
            .appendingPathComponent("patchlens-crash-recovery", isDirectory: true)
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try fileManager.createDirectory(at: tempRoot, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? fileManager.removeItem(at: tempRoot)
    }

    private var recoveryRoot: URL { tempRoot.appendingPathComponent("Recovery", isDirectory: true) }

    private func makeViewModel() -> (ProjectViewModel, RecoveryStore) {
        let store = RecoveryStore(rootURL: recoveryRoot)
        return (ProjectViewModel(recoveryStore: store), store)
    }

    private func makeImage(_ name: String = "shot.png") throws -> ImageAsset {
        let url = tempRoot.appendingPathComponent(name)
        try Data("pixels".utf8).write(to: url)
        return ImageAsset(id: "source", role: .source, path: url.path, width: 32, height: 24, scale: 1, alignmentOffset: nil)
    }

    private func addWork(to viewModel: ProjectViewModel) throws {
        viewModel.project.title = "Settings"
        viewModel.project.images = [try makeImage()]
        viewModel.project.annotations = [
            Annotation(id: "A1", type: .spacing, mode: .single,
                       targetRect: RectValue(x: 1, y: 1, width: 5, height: 5),
                       beforeRect: nil, afterRect: nil, callout: nil,
                       instruction: "Align the toggle.", before: nil, after: nil,
                       priority: .high, classification: nil, doNotChange: false,
                       tags: [], status: .confirmed)
        ]
        viewModel.project.annotationSeq = 1
    }

    func testViewModelWithoutStoreNeverWritesRecovery() throws {
        let viewModel = ProjectViewModel()
        try addWork(to: viewModel)
        viewModel.updateRecoverySnapshot()
        XCTAssertNil(viewModel.recoveryStore)
        XCTAssertFalse(fileManager.fileExists(atPath: recoveryRoot.path))
    }

    func testUnsavedWorkIsAutosavedAndOfferedOnNextLaunch() throws {
        let (viewModel, store) = makeViewModel()
        try addWork(to: viewModel)
        XCTAssertTrue(viewModel.hasUnsavedChanges)

        viewModel.updateRecoverySnapshot()
        store.waitUntilIdle()

        // 次回起動に相当する新しい VM が、退避を未決定として受け取る。
        let (relaunched, _) = makeViewModel()
        let info = try XCTUnwrap(relaunched.pendingRecovery)
        XCTAssertEqual(info.title, "Settings")
        XCTAssertEqual(info.annotationCount, 1)
    }

    func testCleanDocumentRemovesRecovery() throws {
        let (viewModel, store) = makeViewModel()
        try addWork(to: viewModel)
        viewModel.updateRecoverySnapshot()
        store.waitUntilIdle()
        XCTAssertNotNil(store.pendingInfo())

        viewModel.newProject(mode: .single)
        viewModel.updateRecoverySnapshot()
        store.waitUntilIdle()

        XCTAssertNil(store.pendingInfo(), "未保存変更がなくなったら退避を消す")
    }

    func testSuccessfulSaveRemovesRecoveryImmediately() throws {
        let (viewModel, store) = makeViewModel()
        try addWork(to: viewModel)
        viewModel.updateRecoverySnapshot()
        store.waitUntilIdle()

        try viewModel.saveProject(to: tempRoot.appendingPathComponent("Settings.patchlens", isDirectory: true))
        store.waitUntilIdle()

        XCTAssertNil(store.pendingInfo())
        XCTAssertFalse(viewModel.hasUnsavedChanges)
    }

    func testPendingRecoveryIsNotOverwrittenBeforeDecision() throws {
        let (first, store) = makeViewModel()
        try addWork(to: first)
        first.updateRecoverySnapshot()
        store.waitUntilIdle()

        let (relaunched, relaunchedStore) = makeViewModel()
        XCTAssertNotNil(relaunched.pendingRecovery)
        relaunched.project.title = "Different work"
        relaunched.updateRecoverySnapshot()
        relaunched.discardRecoverySnapshotIfIdle()
        relaunched.finalizeRecoveryForTermination()
        relaunchedStore.waitUntilIdle()

        XCTAssertEqual(store.pendingInfo()?.title, "Settings", "復元か破棄を決めるまで前回の作業を上書き・削除しない")
    }

    func testRestoreOpensRecoveredWorkAsUnsavedCopy() throws {
        let (first, store) = makeViewModel()
        try addWork(to: first)
        let original = tempRoot.appendingPathComponent("Original.patchlens", isDirectory: true)
        try first.saveProject(to: original)
        first.project.annotations[0].instruction = "Edited after saving."
        first.updateRecoverySnapshot()
        store.waitUntilIdle()

        let (relaunched, _) = makeViewModel()
        try relaunched.restoreRecoveredProject()

        XCTAssertNil(relaunched.pendingRecovery)
        XCTAssertNil(relaunched.currentFileURL, "元のファイルへ黙って上書きしない")
        XCTAssertEqual(relaunched.recoveredOriginalPath, original.path)
        XCTAssertEqual(relaunched.recoveredOriginalURL?.lastPathComponent, "Original.patchlens")
        XCTAssertTrue(relaunched.hasUnsavedChanges)
        XCTAssertEqual(relaunched.project.annotations.first?.instruction, "Edited after saving.")
        XCTAssertEqual(relaunched.project.annotationSeq, 1)
        XCTAssertFalse(relaunched.canUndo, "復元は Undo で取り消せる編集ではない")
        let image = try XCTUnwrap(relaunched.project.images.first)
        XCTAssertTrue(fileManager.fileExists(atPath: image.path))
        // 元ファイルは変わらない。
        XCTAssertEqual(try ProjectStore().load(from: original).annotations.first?.instruction, "Align the toggle.")
    }

    func testRestoredWorkCanBeSavedAndThenRecoveryIsRemoved() throws {
        let (first, store) = makeViewModel()
        try addWork(to: first)
        first.updateRecoverySnapshot()
        store.waitUntilIdle()

        let (relaunched, relaunchedStore) = makeViewModel()
        try relaunched.restoreRecoveredProject()
        let saved = tempRoot.appendingPathComponent("Recovered copy.patchlens", isDirectory: true)
        try relaunched.saveProject(to: saved)
        relaunchedStore.waitUntilIdle()

        XCTAssertNil(store.pendingInfo())
        XCTAssertNil(relaunched.recoveredOriginalPath)
        let reopened = try ProjectStore().load(from: saved)
        XCTAssertEqual(reopened.annotations.map(\.id), ["A1"])
        let image = try XCTUnwrap(reopened.images.first)
        XCTAssertTrue(image.path.hasPrefix(saved.path), "画像は保存先パッケージへ取り込まれ、退避削除後も残る")
        XCTAssertEqual(try Data(contentsOf: URL(fileURLWithPath: image.path)), Data("pixels".utf8))
    }

    func testDiscardDeletesRecoveryAndResumesAutosave() throws {
        let (first, store) = makeViewModel()
        try addWork(to: first)
        first.updateRecoverySnapshot()
        store.waitUntilIdle()

        let (relaunched, relaunchedStore) = makeViewModel()
        relaunched.discardRecoveredProject()
        relaunchedStore.waitUntilIdle()
        XCTAssertNil(relaunched.pendingRecovery)
        XCTAssertNil(store.pendingInfo())

        relaunched.project.title = "New work"
        relaunched.updateRecoverySnapshot()
        relaunchedStore.waitUntilIdle()
        XCTAssertEqual(store.pendingInfo()?.title, "New work")
    }

    func testUnreadableRecoveryIsSetAsideInsteadOfDeleted() throws {
        let (first, store) = makeViewModel()
        try addWork(to: first)
        first.updateRecoverySnapshot()
        store.waitUntilIdle()
        try Data("{ broken".utf8).write(to: store.packageURL.appendingPathComponent("project.json"))

        let (relaunched, _) = makeViewModel()
        XCTAssertThrowsError(try relaunched.restoreRecoveredProject()) { error in
            guard case PatchLensError.recoveryLoadFailed(let url) = error else {
                return XCTFail("unexpected error: \(error)")
            }
            XCTAssertNotNil(url)
        }
        XCTAssertNil(relaunched.pendingRecovery)
        XCTAssertNil(store.pendingInfo())
        let kept = try fileManager.contentsOfDirectory(atPath: recoveryRoot.path)
        XCTAssertTrue(kept.contains { $0.hasPrefix("Unrecoverable-") })
    }

    func testTerminationWithoutUnsavedChangesClearsStaleRecovery() throws {
        let (viewModel, store) = makeViewModel()
        try addWork(to: viewModel)
        viewModel.updateRecoverySnapshot()
        store.waitUntilIdle()
        viewModel.persistedSnapshot = viewModel.project

        viewModel.finalizeRecoveryForTermination()

        XCTAssertNil(store.pendingInfo())
    }
}
