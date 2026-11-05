import XCTest
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers
@testable import PatchLens

/// Output の同梱設定が既存の編集・保存・Export 経路につながることを検証する。
/// マスク・画像形式・ファイル名衝突は SourceImageRedaction/PackagingTests と合わせて守る。
final class ExportSourceImageSettingTests: XCTestCase {
    private let modes: [ProjectMode] = [.single, .beforeAfter, .variants]

    private func temporaryDirectory() throws -> URL {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("patchlens-source-setting-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory
    }

    private func makeProject(mode: ProjectMode, in directory: URL) throws -> ProjectDocument {
        var project = ProjectDocument.empty(mode: mode)
        project.title = "Source setting \(mode.rawValue)"
        project.goal = "Keep the existing export contract."
        project.exportConfig.outputWidth = 320
        project.exportConfig.outputScale = 1
        project.exportConfig.includeHumanReadable = false
        project.exportConfig.includeZoomedDetails = false
        let roles: [ImageAsset.Role] = mode == .beforeAfter ? [.before, .after]
            : mode == .variants ? [.source, .source] : [.source]
        for (index, role) in roles.enumerated() {
            let url = directory.appendingPathComponent("\(mode.rawValue)-\(index).png")
            let context = try XCTUnwrap(CGContext(
                data: nil, width: 48, height: 32, bitsPerComponent: 8, bytesPerRow: 0,
                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
            context.setFillColor(CGColor(red: 0.2, green: 0.4, blue: 0.6, alpha: 1))
            context.fill(CGRect(x: 0, y: 0, width: 48, height: 32))
            let image = try XCTUnwrap(context.makeImage())
            let destination = try XCTUnwrap(CGImageDestinationCreateWithURL(
                url as CFURL, UTType.png.identifier as CFString, 1, nil))
            CGImageDestinationAddImage(destination, image, nil)
            XCTAssertTrue(CGImageDestinationFinalize(destination))
            project.images.append(ImageAsset(
                id: "image-\(index)", role: role, path: url.path, width: 48, height: 32,
                scale: 1, alignmentOffset: nil,
                variant: mode == .variants ? VariantRef(key: "panel-\(index)", label: "Panel \(index + 1)") : nil))
        }
        return project
    }

    @MainActor
    func testDefaultAndSettingChangePreserveOtherProjectDataInEveryMode() {
        for mode in modes {
            let original = ProjectDocument.empty(mode: mode)
            let viewModel = ProjectViewModel(project: original)
            XCTAssertTrue(viewModel.project.exportConfig.includeSourceImages)
            XCTAssertFalse(viewModel.hasUnsavedChanges)
            XCTAssertFalse(viewModel.canUndo)

            viewModel.updateIncludeSourceImages(true)
            XCTAssertFalse(viewModel.canUndo, "An unchanged setting must not create an edit.")
            viewModel.updateIncludeSourceImages(false)
            var expected = original
            expected.exportConfig.includeSourceImages = false
            XCTAssertEqual(viewModel.project, expected, "Only the inclusion flag should change.")
            XCTAssertTrue(viewModel.hasUnsavedChanges)
            XCTAssertTrue(viewModel.canUndo)
        }
    }

    @MainActor
    func testToggleIsSeparateFromPendingMetadataEditAndSupportsUndoRedo() {
        let viewModel = ProjectViewModel()
        let original = viewModel.project
        viewModel.updateTitle("Pending title")
        viewModel.updateIncludeSourceImages(false)

        viewModel.undo()
        XCTAssertTrue(viewModel.project.exportConfig.includeSourceImages)
        XCTAssertEqual(viewModel.project.title, "Pending title")
        viewModel.undo()
        XCTAssertEqual(viewModel.project, original)
        XCTAssertFalse(viewModel.hasUnsavedChanges)
        viewModel.redo()
        XCTAssertEqual(viewModel.project.title, "Pending title")
        XCTAssertTrue(viewModel.project.exportConfig.includeSourceImages)
        viewModel.redo()
        XCTAssertFalse(viewModel.project.exportConfig.includeSourceImages)
        XCTAssertEqual(viewModel.project.title, "Pending title")
    }

    @MainActor
    func testUnchangedSettingPreservesRedoHistory() {
        let viewModel = ProjectViewModel()
        viewModel.updateIncludeSourceImages(false)
        viewModel.undo()
        XCTAssertTrue(viewModel.canRedo)
        viewModel.updateIncludeSourceImages(true)
        XCTAssertTrue(viewModel.canRedo)
        viewModel.redo()
        XCTAssertFalse(viewModel.project.exportConfig.includeSourceImages)
    }

    @MainActor
    func testBothSettingValuesSurviveSaveAndReopenInEveryMode() throws {
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        for mode in modes {
            let original = try makeProject(mode: mode, in: directory)
            let originalBytes = try original.images.map { try Data(contentsOf: URL(fileURLWithPath: $0.path)) }
            let viewModel = ProjectViewModel(project: original)
            let package = directory.appendingPathComponent("\(mode.rawValue).patchlens", isDirectory: true)
            for includeSources in [false, true] {
                viewModel.updateIncludeSourceImages(includeSources)
                try viewModel.saveProject(to: package)
                XCTAssertFalse(viewModel.hasUnsavedChanges)
                let reopened = ProjectViewModel()
                try reopened.openProject(at: package)
                XCTAssertEqual(reopened.project.exportConfig.includeSourceImages, includeSources)
                XCTAssertEqual(reopened.project.mode, mode)
                XCTAssertEqual(reopened.project.title, original.title)
                XCTAssertEqual(reopened.project.goal, original.goal)
                XCTAssertEqual(reopened.project.images.map(\.role), original.images.map(\.role))
                XCTAssertEqual(reopened.project.images.map(\.variant), original.images.map(\.variant))
                let reopenedBytes = try reopened.project.images.map { try Data(contentsOf: URL(fileURLWithPath: $0.path)) }
                XCTAssertEqual(reopenedBytes, originalBytes)
                XCTAssertFalse(reopened.hasUnsavedChanges)
            }
        }
    }

    @MainActor
    func testViewModelExportHonorsSettingWithoutRemovingPriorExportsOrOriginals() async throws {
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        for mode in modes {
            let original = try makeProject(mode: mode, in: directory)
            let originalBytes = try original.images.map { try Data(contentsOf: URL(fileURLWithPath: $0.path)) }
            let viewModel = ProjectViewModel(project: original)
            var previousCopies: [URL] = []
            for includeSources in [true, false] {
                viewModel.updateIncludeSourceImages(includeSources)
                let result = try await viewModel.export(to: directory)
                let mandatory = [result.readmePath, result.manifestPath, result.annotatedImagePath,
                                 result.markdownPath, result.annotationsJsonPath]
                for url in mandatory {
                    XCTAssertTrue(FileManager.default.fileExists(atPath: url.path), url.path)
                    XCTAssertFalse(try Data(contentsOf: url).isEmpty, url.path)
                }
                let manifest = try XCTUnwrap(JSONSerialization.jsonObject(
                    with: Data(contentsOf: result.manifestPath)) as? [String: Any])
                let files = try XCTUnwrap(manifest["files"] as? [[String: Any]])
                XCTAssertEqual(files.contains { $0["name"] as? String == "source-images/" }, includeSources)
                let readme = try String(contentsOf: result.readmePath, encoding: .utf8)
                XCTAssertEqual(readme.contains("`source-images/`"), includeSources)
                let sourceDirectory = result.folderURL.appendingPathComponent("source-images", isDirectory: true)
                XCTAssertEqual(FileManager.default.fileExists(atPath: sourceDirectory.path), includeSources)
                if includeSources {
                    let copies = try XCTUnwrap(result.sourceImageCopies)
                    XCTAssertEqual(copies.count, original.images.count)
                    for (index, copy) in copies.enumerated() {
                        let source = try XCTUnwrap(CGImageSourceCreateWithURL(copy as CFURL, nil))
                        XCTAssertEqual(CGImageSourceGetType(source) as String?, UTType.png.identifier)
                        let image = try XCTUnwrap(CGImageSourceCreateImageAtIndex(source, 0, nil))
                        XCTAssertEqual(image.width, 48)
                        XCTAssertEqual(image.height, 32)
                        XCTAssertEqual(try Data(contentsOf: copy), originalBytes[index])
                    }
                    previousCopies = copies
                } else {
                    XCTAssertNil(result.sourceImageCopies)
                    for (index, copy) in previousCopies.enumerated() {
                        XCTAssertEqual(try Data(contentsOf: copy), originalBytes[index],
                                       "Changing the setting must not rewrite or delete earlier exports.")
                    }
                }
                let currentBytes = try original.images.map { try Data(contentsOf: URL(fileURLWithPath: $0.path)) }
                XCTAssertEqual(currentBytes, originalBytes, "Export must not modify input images.")
                let annotated = try XCTUnwrap(CGImageSourceCreateWithURL(result.annotatedImagePath as CFURL, nil))
                XCTAssertNotNil(CGImageSourceCreateImageAtIndex(annotated, 0, nil),
                                "Turning off separate source copies still produces the annotated screenshot.")
            }
        }
    }
}
