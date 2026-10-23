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

    func testModelValidationFailurePreservesPreviousLoadablePackage() throws {
        let store = ProjectStore()
        let packageURL = tempRoot.appendingPathComponent("document.patchlens", isDirectory: true)
        var project = ProjectDocument.empty()
        project.images = [try makeAsset(directory: "original", bytes: "original pixels")]
        try store.save(project, to: packageURL)
        let jsonURL = packageURL.appendingPathComponent("project.json")
        let originalJSON = try Data(contentsOf: jsonURL)
        let originalImagePath = try XCTUnwrap(store.load(from: packageURL).images.first).path

        project.images = [try makeAsset(directory: "replacement", bytes: "replacement pixels")]
        // これは JSONEncoder には正当な有限数だが、再読込時のモデル検証では拒否される。
        project.redactions = [Redaction(id: "M1", rect: RectValue(x: 0, y: 0, width: 1, height: 1),
                                         style: .blur, radius: 1e300)]

        XCTAssertThrowsError(try store.save(project, to: packageURL))

        XCTAssertEqual(try Data(contentsOf: jsonURL), originalJSON)
        XCTAssertEqual(try Data(contentsOf: URL(fileURLWithPath: originalImagePath)), Data("original pixels".utf8))
        XCTAssertEqual(try store.load(from: packageURL).images.first?.path, originalImagePath)
    }

    func testInvalidImageDimensionsCannotReplacePreviousPackage() throws {
        let store = ProjectStore()
        let packageURL = tempRoot.appendingPathComponent("document.patchlens", isDirectory: true)
        var original = ProjectDocument.empty()
        original.images = [try makeAsset(directory: "original", bytes: "original pixels")]
        try store.save(original, to: packageURL)
        let jsonURL = packageURL.appendingPathComponent("project.json")
        let originalJSON = try Data(contentsOf: jsonURL)
        let originalPath = try XCTUnwrap(store.load(from: packageURL).images.first).path
        var invalid = try makeAsset(directory: "invalid", bytes: "replacement pixels")
        invalid.width = Int.max

        for isVerifyImage in [false, true] {
            var project = original
            if isVerifyImage {
                project.verifyImageRef = invalid
            } else {
                project.images = [invalid]
            }
            XCTAssertThrowsError(try store.save(project, to: packageURL))
            XCTAssertEqual(try Data(contentsOf: jsonURL), originalJSON)
            XCTAssertEqual(try Data(contentsOf: URL(fileURLWithPath: originalPath)), Data("original pixels".utf8))
            XCTAssertEqual(try store.load(from: packageURL).images.first?.path, originalPath)
        }
    }

    func testInvalidHistoryImageDimensionsAreRejectedBeforePackaging() throws {
        let store = ProjectStore()
        let packageURL = tempRoot.appendingPathComponent("document.patchlens", isDirectory: true)
        try store.save(.empty(), to: packageURL)
        let jsonURL = packageURL.appendingPathComponent("project.json")
        let originalJSON = try Data(contentsOf: jsonURL)
        var invalid = try makeAsset(directory: "history", bytes: "history pixels")
        invalid.height = Int.max

        XCTAssertThrowsError(try store.save(.empty(), to: packageURL, preserving: [invalid]))

        XCTAssertEqual(try Data(contentsOf: jsonURL), originalJSON)
        XCTAssertTrue(try fileManager.contentsOfDirectory(atPath: packageURL.appendingPathComponent("images").path).isEmpty)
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

    /// 隠しファイル名の画像も、差し替え後は孤児として整理する。
    func testHiddenPackageImageIsPrunedAfterReplacement() throws {
        let store = ProjectStore()
        let packageURL = tempRoot.appendingPathComponent("document.patchlens", isDirectory: true)
        let hiddenDir = tempRoot.appendingPathComponent("hidden", isDirectory: true)
        try fileManager.createDirectory(at: hiddenDir, withIntermediateDirectories: true)
        let hiddenURL = hiddenDir.appendingPathComponent(".shot.png")
        try Data("hidden pixels".utf8).write(to: hiddenURL)
        var project = ProjectDocument.empty()
        project.images = [ImageAsset(id: "hidden", role: .source, path: hiddenURL.path,
                                     width: 1, height: 1, scale: 1, alignmentOffset: nil)]
        try store.save(project, to: packageURL)
        let packagedPath = try XCTUnwrap(store.load(from: packageURL).images.first).path
        XCTAssertEqual(try Data(contentsOf: URL(fileURLWithPath: packagedPath)), Data("hidden pixels".utf8))

        project.images = [try makeAsset(directory: "replacement", bytes: "replacement pixels")]
        try store.save(project, to: packageURL)

        XCTAssertFalse(fileManager.fileExists(atPath: packagedPath))
        let entries = try fileManager.contentsOfDirectory(
            at: packageURL.appendingPathComponent("images"), includingPropertiesForKeys: nil)
        XCTAssertEqual(entries.map(\.lastPathComponent), ["screenshot.png"])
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

    func testSaveRejectsLinkedImagesDirectoryWithoutChangingExistingFiles() throws {
        let packageURL = tempRoot.appendingPathComponent("document.patchlens", isDirectory: true)
        try fileManager.createDirectory(at: packageURL, withIntermediateDirectories: true)
        let jsonURL = packageURL.appendingPathComponent("project.json")
        let originalJSON = try JSONEncoder().encode(ProjectDocument.empty())
        try originalJSON.write(to: jsonURL)
        let outsideAsset = try makeAsset(directory: "outside", bytes: "preserve outside pixels")
        let outsideDirectory = URL(fileURLWithPath: outsideAsset.path).deletingLastPathComponent()
        try fileManager.createSymbolicLink(at: packageURL.appendingPathComponent("images"),
                                          withDestinationURL: outsideDirectory)

        XCTAssertThrowsError(try ProjectStore().save(.empty(), to: packageURL))

        XCTAssertEqual(try Data(contentsOf: jsonURL), originalJSON)
        XCTAssertEqual(try Data(contentsOf: URL(fileURLWithPath: outsideAsset.path)),
                       Data("preserve outside pixels".utf8))
    }

    func testSaveRejectsDanglingImagesDirectoryLink() throws {
        let packageURL = tempRoot.appendingPathComponent("document.patchlens", isDirectory: true)
        try fileManager.createDirectory(at: packageURL, withIntermediateDirectories: true)
        let missingDirectory = tempRoot.appendingPathComponent("missing", isDirectory: true)
        try fileManager.createSymbolicLink(at: packageURL.appendingPathComponent("images"),
                                          withDestinationURL: missingDirectory)

        XCTAssertThrowsError(try ProjectStore().save(.empty(), to: packageURL))
        XCTAssertFalse(fileManager.fileExists(atPath: missingDirectory.path))
        XCTAssertFalse(fileManager.fileExists(atPath: packageURL.appendingPathComponent("project.json").path))
    }

    func testSaveMaterializesAnImportedImageLink() throws {
        let asset = try makeAsset(directory: "original", bytes: "original pixels")
        let linkURL = tempRoot.appendingPathComponent("linked.png")
        try fileManager.createSymbolicLink(at: linkURL, withDestinationURL: URL(fileURLWithPath: asset.path))
        var project = ProjectDocument.empty()
        var linkedAsset = asset
        linkedAsset.path = linkURL.path
        project.images = [linkedAsset]
        let packageURL = tempRoot.appendingPathComponent("document.patchlens", isDirectory: true)
        let store = ProjectStore()

        try store.save(project, to: packageURL)
        try fileManager.removeItem(at: URL(fileURLWithPath: asset.path))
        try fileManager.removeItem(at: linkURL)

        let packagedPath = try XCTUnwrap(store.load(from: packageURL).images.first).path
        let attributes = try fileManager.attributesOfItem(atPath: packagedPath)
        XCTAssertEqual(attributes[.type] as? FileAttributeType, .typeRegular)
        XCTAssertEqual(try Data(contentsOf: URL(fileURLWithPath: packagedPath)), Data("original pixels".utf8))
    }

    func testSaveRejectsDirectoryImageSource() throws {
        var asset = try makeAsset(directory: "source-directory", bytes: "nested contents")
        let sourceURL = URL(fileURLWithPath: asset.path)
        asset.path = sourceURL.deletingLastPathComponent().path
        var project = ProjectDocument.empty()
        project.images = [asset]
        let packageURL = tempRoot.appendingPathComponent("document.patchlens", isDirectory: true)

        XCTAssertThrowsError(try ProjectStore().save(project, to: packageURL))
        XCTAssertEqual(try Data(contentsOf: sourceURL), Data("nested contents".utf8))
        XCTAssertFalse(fileManager.fileExists(atPath: packageURL.appendingPathComponent("project.json").path))
    }

    func testLoadAndSaveRejectEscapingRelativeImageReferences() throws {
        let outsideAsset = try makeAsset(directory: "document.patchlens-sibling", bytes: "outside pixels")
        let packageURL = tempRoot.appendingPathComponent("document.patchlens", isDirectory: true)
        try fileManager.createDirectory(at: packageURL, withIntermediateDirectories: true)
        for isVerifyImage in [false, true] {
            var project = ProjectDocument.empty()
            var asset = outsideAsset
            asset.path = "../document.patchlens-sibling/screenshot.png"
            if isVerifyImage {
                project.verifyImageRef = asset
            } else {
                project.images = [asset]
            }
            let jsonURL = packageURL.appendingPathComponent("project.json")
            let originalJSON = try JSONEncoder().encode(project)
            try originalJSON.write(to: jsonURL)

            XCTAssertThrowsError(try ProjectStore().load(from: packageURL))
            XCTAssertThrowsError(try ProjectStore().save(project, to: packageURL))
            XCTAssertEqual(try Data(contentsOf: jsonURL), originalJSON)
        }
    }

    func testLoadRejectsRelativeImageLinkOutsidePackage() throws {
        let outsideAsset = try makeAsset(directory: "outside", bytes: "outside pixels")
        let packageURL = tempRoot.appendingPathComponent("document.patchlens", isDirectory: true)
        let imagesURL = packageURL.appendingPathComponent("images", isDirectory: true)
        try fileManager.createDirectory(at: imagesURL, withIntermediateDirectories: true)
        try fileManager.createSymbolicLink(at: imagesURL.appendingPathComponent("linked.png"),
                                          withDestinationURL: URL(fileURLWithPath: outsideAsset.path))
        var project = ProjectDocument.empty()
        var asset = outsideAsset
        asset.path = "images/linked.png"
        project.images = [asset]
        try JSONEncoder().encode(project).write(to: packageURL.appendingPathComponent("project.json"))

        XCTAssertThrowsError(try ProjectStore().load(from: packageURL))
    }

    func testLoadPreservesLegacyAbsoluteImageReferences() throws {
        let outsideAsset = try makeAsset(directory: "legacy", bytes: "legacy pixels")
        let packageURL = tempRoot.appendingPathComponent("document.patchlens", isDirectory: true)
        try fileManager.createDirectory(at: packageURL, withIntermediateDirectories: true)
        var project = ProjectDocument.empty()
        project.schemaVersion = "1.0.0"
        project.images = [outsideAsset]
        try JSONEncoder().encode(project).write(to: packageURL.appendingPathComponent("project.json"))

        let loaded = try ProjectStore().load(from: packageURL)

        XCTAssertEqual(loaded.images.first?.path, outsideAsset.path)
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
