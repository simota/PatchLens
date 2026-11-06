import Foundation
import XCTest
@testable import PatchLens

/// 未保存作業の自動退避（docs/spec/21）の保存領域。ユーザーのファイルには書き込まず、
/// 退避領域だけで project.json と画像を自己完結させることを確認する。
final class RecoveryStoreTests: XCTestCase {
    private let fileManager = FileManager.default
    private var tempRoot: URL!

    override func setUpWithError() throws {
        tempRoot = fileManager.temporaryDirectory
            .appendingPathComponent("patchlens-recovery-store", isDirectory: true)
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try fileManager.createDirectory(at: tempRoot, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? fileManager.removeItem(at: tempRoot)
    }

    private func makeStore() -> RecoveryStore {
        RecoveryStore(rootURL: tempRoot.appendingPathComponent("Recovery", isDirectory: true))
    }

    private func makeAsset(_ name: String, bytes: String, id: String = "source") throws -> ImageAsset {
        let dir = tempRoot.appendingPathComponent("sources", isDirectory: true)
        try fileManager.createDirectory(at: dir, withIntermediateDirectories: true)
        let url = dir.appendingPathComponent(name)
        try Data(bytes.utf8).write(to: url)
        return ImageAsset(id: id, role: .source, path: url.path, width: 10, height: 10, scale: 1, alignmentOffset: nil)
    }

    private func makeProject(image: ImageAsset?) -> ProjectDocument {
        var project = ProjectDocument.empty(mode: .single)
        project.title = "Checkout"
        project.images = image.map { [$0] } ?? []
        project.annotations = [
            Annotation(id: "A1", type: .spacing, mode: .single,
                       targetRect: RectValue(x: 1, y: 1, width: 5, height: 5),
                       beforeRect: nil, afterRect: nil, callout: nil,
                       instruction: "Increase padding.", before: nil, after: nil,
                       priority: .high, classification: nil, doNotChange: false,
                       tags: [], status: .confirmed)
        ]
        return project
    }

    private func recoveryImageEntries(_ store: RecoveryStore) throws -> [String] {
        let dir = store.packageURL.appendingPathComponent("images", isDirectory: true)
        guard fileManager.fileExists(atPath: dir.path) else { return [] }
        return try fileManager.contentsOfDirectory(atPath: dir.path).sorted()
    }

    func testNoPendingRecoveryWhenNothingWasWritten() {
        XCTAssertNil(makeStore().pendingInfo())
    }

    func testWrittenSnapshotRoundTripsWithCopiedImageAndSummary() throws {
        let store = makeStore()
        let asset = try makeAsset("shot.png", bytes: "pixels")
        let project = makeProject(image: asset)

        store.write(project, originalPath: "/Users/someone/Checkout.patchlens")
        store.waitUntilIdle()

        let info = try XCTUnwrap(store.pendingInfo())
        XCTAssertEqual(info.title, "Checkout")
        XCTAssertEqual(info.mode, .single)
        XCTAssertEqual(info.annotationCount, 1)
        XCTAssertEqual(info.imageCount, 1)
        XCTAssertEqual(info.originalPath, "/Users/someone/Checkout.patchlens")

        let loaded = try store.loadProject()
        XCTAssertEqual(loaded.annotations, project.annotations)
        XCTAssertEqual(loaded.title, project.title)
        let restoredImage = try XCTUnwrap(loaded.images.first)
        XCTAssertTrue(restoredImage.path.hasPrefix(store.packageURL.path), "画像は退避領域内を指す")
        XCTAssertEqual(try Data(contentsOf: URL(fileURLWithPath: restoredImage.path)), Data("pixels".utf8))
        // 元の取り込み画像は変更しない。
        XCTAssertEqual(try Data(contentsOf: URL(fileURLWithPath: asset.path)), Data("pixels".utf8))
    }

    func testUnchangedSourceImageIsCopiedOnlyOnce() throws {
        let store = makeStore()
        var project = makeProject(image: try makeAsset("shot.png", bytes: "pixels"))
        store.write(project, originalPath: nil)
        store.waitUntilIdle()
        let first = try recoveryImageEntries(store)

        project.annotations[0].instruction = "Edited again."
        store.write(project, originalPath: nil)
        store.waitUntilIdle()

        XCTAssertEqual(first.count, 1)
        XCTAssertEqual(try recoveryImageEntries(store), first, "同じ取り込み元は再コピーしない")
        XCTAssertEqual(try store.loadProject().annotations.first?.instruction, "Edited again.")
    }

    func testReplacedImageIsPrunedFromRecovery() throws {
        let store = makeStore()
        var project = makeProject(image: try makeAsset("old.png", bytes: "old"))
        store.write(project, originalPath: nil)
        store.waitUntilIdle()
        let oldEntries = try recoveryImageEntries(store)

        project.images = [try makeAsset("new.png", bytes: "new")]
        store.write(project, originalPath: nil)
        store.waitUntilIdle()

        let entries = try recoveryImageEntries(store)
        XCTAssertEqual(entries.count, 1)
        XCTAssertNotEqual(entries, oldEntries)
        let restored = try XCTUnwrap(store.loadProject().images.first)
        XCTAssertEqual(try Data(contentsOf: URL(fileURLWithPath: restored.path)), Data("new".utf8))
    }

    func testSameNamedSourcesFromDifferentFoldersDoNotCollide() throws {
        let store = makeStore()
        let dirA = tempRoot.appendingPathComponent("a", isDirectory: true)
        let dirB = tempRoot.appendingPathComponent("b", isDirectory: true)
        try fileManager.createDirectory(at: dirA, withIntermediateDirectories: true)
        try fileManager.createDirectory(at: dirB, withIntermediateDirectories: true)
        try Data("before".utf8).write(to: dirA.appendingPathComponent("screen.png"))
        try Data("after".utf8).write(to: dirB.appendingPathComponent("screen.png"))
        var project = ProjectDocument.empty(mode: .beforeAfter)
        project.images = [
            ImageAsset(id: "before", role: .before, path: dirA.appendingPathComponent("screen.png").path,
                       width: 10, height: 10, scale: 1, alignmentOffset: nil),
            ImageAsset(id: "after", role: .after, path: dirB.appendingPathComponent("screen.png").path,
                       width: 10, height: 10, scale: 1, alignmentOffset: nil),
        ]

        store.write(project, originalPath: nil)
        store.waitUntilIdle()

        let loaded = try store.loadProject()
        let bytes = try loaded.images.map { try Data(contentsOf: URL(fileURLWithPath: $0.path)) }
        XCTAssertEqual(bytes, [Data("before".utf8), Data("after".utf8)])
    }

    func testMissingSourceImageStillSavesAnnotations() throws {
        let store = makeStore()
        var project = makeProject(image: nil)
        project.images = [ImageAsset(id: "source", role: .source, path: tempRoot.appendingPathComponent("gone.png").path,
                                     width: 10, height: 10, scale: 1, alignmentOffset: nil)]

        store.write(project, originalPath: nil)
        store.waitUntilIdle()

        let loaded = try store.loadProject()
        XCTAssertEqual(loaded.annotations.map(\.id), ["A1"], "画像が読めなくても注釈の作業は守る")
        XCTAssertEqual(loaded.images.first?.path, project.images.first?.path)
    }

    func testInvalidModelDoesNotReplacePreviousSnapshot() throws {
        let store = makeStore()
        var project = makeProject(image: try makeAsset("shot.png", bytes: "pixels"))
        store.write(project, originalPath: nil)
        store.waitUntilIdle()
        let jsonURL = store.packageURL.appendingPathComponent("project.json")
        let previous = try Data(contentsOf: jsonURL)

        project.exportConfig.outputScale = .infinity
        store.write(project, originalPath: nil)
        store.waitUntilIdle()

        XCTAssertEqual(try Data(contentsOf: jsonURL), previous)
        XCTAssertNoThrow(try store.loadProject())
    }

    func testClearRemovesSnapshot() throws {
        let store = makeStore()
        store.write(makeProject(image: try makeAsset("shot.png", bytes: "pixels")), originalPath: nil)
        store.clear()
        store.waitUntilIdle()

        XCTAssertNil(store.pendingInfo())
        XCTAssertFalse(fileManager.fileExists(atPath: store.packageURL.path))
        XCTAssertFalse(fileManager.fileExists(atPath: store.infoURL.path))
    }

    func testUnreadableSummaryStillOffersRecovery() throws {
        let store = makeStore()
        store.write(makeProject(image: nil), originalPath: nil)
        store.waitUntilIdle()
        try Data("{ not json".utf8).write(to: store.infoURL)

        XCTAssertNotNil(store.pendingInfo(), "概要が壊れていても作業内容があれば復元を提案する")
        XCTAssertEqual(try store.loadProject().annotations.map(\.id), ["A1"])
    }

    func testQuarantineSetsUnreadableSnapshotAside() throws {
        let store = makeStore()
        store.write(makeProject(image: nil), originalPath: nil)
        store.waitUntilIdle()
        try Data("{ broken".utf8).write(to: store.packageURL.appendingPathComponent("project.json"))
        XCTAssertThrowsError(try store.loadProject())

        let setAside = try XCTUnwrap(store.quarantine())

        XCTAssertNil(store.pendingInfo())
        XCTAssertTrue(fileManager.fileExists(atPath: setAside.appendingPathComponent("project.json").path),
                      "読めない退避も削除せず残す")
    }

    func testRestoredSessionKeepsImagesReferencedByHistory() throws {
        let store = makeStore()
        store.write(makeProject(image: try makeAsset("shot.png", bytes: "pixels")), originalPath: nil)
        store.waitUntilIdle()
        // 復元後のセッション: 現在の画像も履歴の画像も退避領域を指す。
        let restored = try store.loadProject()
        let historyImage = try XCTUnwrap(restored.images.first)
        var edited = restored
        edited.images = [try makeAsset("replacement.png", bytes: "replacement")]

        store.write(edited, preserving: [historyImage], originalPath: nil)
        store.waitUntilIdle()

        XCTAssertTrue(fileManager.fileExists(atPath: historyImage.path), "Undo で戻る画像を整理で消さない")
        XCTAssertEqual(try recoveryImageEntries(store).count, 2)
    }

    func testRestoredImagesAreReusedWithoutCopying() throws {
        let store = makeStore()
        store.write(makeProject(image: try makeAsset("shot.png", bytes: "pixels")), originalPath: nil)
        store.waitUntilIdle()
        let entries = try recoveryImageEntries(store)

        var restored = try store.loadProject()
        restored.annotations[0].instruction = "Changed after restore."
        store.write(restored, originalPath: nil)
        store.waitUntilIdle()

        XCTAssertEqual(try recoveryImageEntries(store), entries)
        let image = try XCTUnwrap(store.loadProject().images.first)
        XCTAssertEqual(try Data(contentsOf: URL(fileURLWithPath: image.path)), Data("pixels".utf8))
    }
}
