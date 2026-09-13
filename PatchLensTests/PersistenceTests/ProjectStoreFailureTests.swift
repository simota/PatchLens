import Foundation
import XCTest
@testable import PatchLens

final class ProjectStoreFailureTests: XCTestCase {
    private let fileManager = FileManager.default
    private var tempRoot: URL!

    override func setUpWithError() throws {
        tempRoot = fileManager.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try fileManager.createDirectory(at: tempRoot, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try fileManager.removeItem(at: tempRoot)
    }

    /// 画像差し替え後の JSON encode が失敗しても、旧 JSON と旧画像は一致したまま残る。
    func testFailedSavePreservesImageReferencedByPreviousJSON() throws {
        let store = ProjectStore()
        let packageURL = tempRoot.appendingPathComponent("document.patchlens", isDirectory: true)
        var project = ProjectDocument.empty()
        project.images = [try makeAsset(directory: "original", bytes: "original pixels")]
        try store.save(project, to: packageURL)
        let jsonURL = packageURL.appendingPathComponent("project.json")
        let originalJSON = try Data(contentsOf: jsonURL)
        let originalImageURL = URL(fileURLWithPath: try XCTUnwrap(store.load(from: packageURL).images.first).path)
        let originalImage = try Data(contentsOf: originalImageURL)

        project.images = [try makeAsset(directory: "replacement", bytes: "replacement pixels")]
        // JSONEncoder は非有限数を拒否する。ファイル権限に依存せず、コピー後の失敗を再現する。
        project.exportConfig.outputScale = .infinity
        XCTAssertThrowsError(try store.save(project, to: packageURL))

        XCTAssertEqual(try Data(contentsOf: jsonURL), originalJSON)
        XCTAssertEqual(try Data(contentsOf: originalImageURL), originalImage)
        let loaded = try store.load(from: packageURL)
        XCTAssertEqual(try Data(contentsOf: URL(fileURLWithPath: XCTUnwrap(loaded.images.first).path)), originalImage)
    }

    /// 成功した保存では、新画像の安全な別名への切り替え後に旧画像を削除する。
    func testSuccessfulReplacementPrunesPreviousImageAfterCommittingJSON() throws {
        let store = ProjectStore()
        let packageURL = tempRoot.appendingPathComponent("document.patchlens", isDirectory: true)
        var project = ProjectDocument.empty()
        project.images = [try makeAsset(directory: "original", bytes: "original pixels")]
        try store.save(project, to: packageURL)
        let originalPath = try XCTUnwrap(store.load(from: packageURL).images.first).path

        project.images = [try makeAsset(directory: "replacement", bytes: "replacement pixels")]
        try store.save(project, to: packageURL)

        let replacement = try XCTUnwrap(store.load(from: packageURL).images.first)
        XCTAssertNotEqual(replacement.path, originalPath)
        XCTAssertEqual(try Data(contentsOf: URL(fileURLWithPath: replacement.path)), Data("replacement pixels".utf8))
        XCTAssertFalse(fileManager.fileExists(atPath: originalPath))
        let entries = try fileManager.contentsOfDirectory(
            at: packageURL.appendingPathComponent("images"), includingPropertiesForKeys: nil)
        XCTAssertEqual(entries.count, 1)
    }

    func testPruningPreservesSubdirectoriesAndTheirContents() throws {
        let store = ProjectStore()
        let packageURL = tempRoot.appendingPathComponent("document.patchlens", isDirectory: true)
        let nestedURL = packageURL.appendingPathComponent("images/archive", isDirectory: true)
        try fileManager.createDirectory(at: nestedURL, withIntermediateDirectories: true)
        let nestedFileURL = nestedURL.appendingPathComponent("notes.txt")
        let contents = Data("preserve nested contents".utf8)
        try contents.write(to: nestedFileURL)

        try store.save(.empty(), to: packageURL)

        XCTAssertEqual(try Data(contentsOf: nestedFileURL), contents)
    }

    func testHistoryImagesWithReusedIDsKeepDistinctPixelsAndAreEventuallyPruned() throws {
        let store = ProjectStore()
        let packageURL = tempRoot.appendingPathComponent("document.patchlens", isDirectory: true)
        var currentImage = try makeAsset(directory: "current", bytes: "current pixels")
        var historyImage = try makeAsset(directory: "history", bytes: "history pixels")
        currentImage.id = "v1"
        historyImage.id = "v1"
        var project = ProjectDocument.empty()
        project.images = [currentImage]

        let saved = try store.save(project, to: packageURL, preserving: [historyImage, historyImage])
        let currentPath = try XCTUnwrap(saved.absolutePathsBySourcePath[currentImage.path])
        let historyPath = try XCTUnwrap(saved.absolutePathsBySourcePath[historyImage.path])
        XCTAssertNotEqual(currentPath, historyPath)
        XCTAssertEqual(try Data(contentsOf: URL(fileURLWithPath: currentPath)), Data("current pixels".utf8))
        XCTAssertEqual(try Data(contentsOf: URL(fileURLWithPath: historyPath)), Data("history pixels".utf8))
        XCTAssertEqual(try store.load(from: packageURL).images.count, 1)
        let imageDir = packageURL.appendingPathComponent("images")
        XCTAssertEqual(try fileManager.contentsOfDirectory(atPath: imageDir.path).count, 2,
                       "同じ履歴画像を複数エントリが参照しても画像ファイルを重複作成しない")

        let current = store.resolveAbsolutePaths(saved.project, packageURL: packageURL)
        try store.save(current, to: packageURL)
        XCTAssertFalse(fileManager.fileExists(atPath: historyPath))
        XCTAssertTrue(fileManager.fileExists(atPath: currentPath))
    }

    private func makeAsset(directory: String, bytes: String) throws -> ImageAsset {
        let sourceDir = tempRoot.appendingPathComponent(directory, isDirectory: true)
        try fileManager.createDirectory(at: sourceDir, withIntermediateDirectories: true)
        let sourceURL = sourceDir.appendingPathComponent("screenshot.png")
        // ProjectStore は画像の生バイトをコピーするため、デコード不要の合成データで検証する。
        try Data(bytes.utf8).write(to: sourceURL)
        return ImageAsset(id: directory, role: .source, path: sourceURL.path,
                          width: 1, height: 1, scale: 1, alignmentOffset: nil)
    }
}
