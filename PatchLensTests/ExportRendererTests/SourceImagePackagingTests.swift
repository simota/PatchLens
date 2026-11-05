import XCTest
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers
@testable import PatchLens

/// source-images/ が PNG の通常ファイルとして自己完結し、名前衝突で画像を失わないことを検証する。
final class SourceImagePackagingTests: XCTestCase {
    private struct SourceMapping: Decodable, Equatable {
        var imageRef: ImageRef
        var file: String
        var width: Int
        var height: Int
    }

    private struct SourceManifest: Decodable {
        var sourceImages: [SourceMapping]
    }

    private func mappings(in result: ExportResult) throws -> [SourceMapping] {
        try JSONDecoder().decode(SourceManifest.self, from: Data(contentsOf: result.manifestPath)).sourceImages
    }

    private func temporaryDirectory() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private func writeImage(to url: URL, width: Int, type: UTType = .png) throws {
        let context = try XCTUnwrap(CGContext(
            data: nil, width: width, height: 24, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        context.setFillColor(CGColor(red: 0.2, green: 0.5, blue: 0.8, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: 24))
        let image = try XCTUnwrap(context.makeImage())
        let destination = try XCTUnwrap(CGImageDestinationCreateWithURL(
            url as CFURL, type.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(destination, image, nil)
        XCTAssertTrue(CGImageDestinationFinalize(destination))
    }

    private func asset(at url: URL, width: Int, variantKey: String? = nil) -> ImageAsset {
        ImageAsset(id: url.lastPathComponent, role: .source, path: url.path,
                   width: width, height: 24, scale: 1, alignmentOffset: nil,
                   variant: variantKey.map { VariantRef(key: $0, label: $0) })
    }

    private var config: ExportConfig {
        var config = ExportConfig.default
        config.outputWidth = 320
        config.outputScale = 1
        config.includeHumanReadable = false
        config.includeZoomedDetails = false
        return config
    }

    func testJPEGAndTIFFSourcesAreEncodedAsPNG() async throws {
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        for type in [UTType.jpeg, UTType.tiff] {
            let fileExtension = try XCTUnwrap(type.preferredFilenameExtension)
            let sourceURL = directory.appendingPathComponent("input.\(fileExtension)")
            try writeImage(to: sourceURL, width: 40, type: type)
            var project = ProjectDocument.empty()
            project.images = [asset(at: sourceURL, width: 40)]
            let result = try await ExportRenderer().exportPackage(
                project: project, config: config,
                to: directory.appendingPathComponent("export-\(type.identifier)"))

            let copyURL = try XCTUnwrap(result.sourceImageCopies?.first)
            XCTAssertEqual(copyURL.lastPathComponent, "source.png")
            let copy = try XCTUnwrap(CGImageSourceCreateWithURL(copyURL as CFURL, nil))
            XCTAssertEqual(CGImageSourceGetType(copy) as String?, UTType.png.identifier)
            let image = try XCTUnwrap(CGImageSourceCreateImageAtIndex(copy, 0, nil))
            XCTAssertEqual(image.width, 40)
            XCTAssertEqual(image.height, 24)
            XCTAssertTrue(FileManager.default.fileExists(atPath: sourceURL.path))
            XCTAssertEqual(try mappings(in: result), [SourceMapping(
                imageRef: ImageRef(kind: .role, value: "source"),
                file: "source-images/source.png", width: 40, height: 24)])
        }
    }

    func testCaseInsensitiveVariantFilenameCollisionsKeepEveryImage() async throws {
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let keys = ["Web", "web", "web-2", "Σ", "ς", "σ"]
        let widths = [24, 32, 40, 48, 56, 64]
        var project = ProjectDocument.empty(mode: .variants)
        for (index, key) in keys.enumerated() {
            let sourceURL = directory.appendingPathComponent("input-\(index).png")
            try writeImage(to: sourceURL, width: widths[index])
            project.images.append(asset(at: sourceURL, width: widths[index], variantKey: key))
        }
        let result = try await ExportRenderer().exportPackage(
            project: project, config: config, to: directory.appendingPathComponent("export"))
        let copies = try XCTUnwrap(result.sourceImageCopies)
        XCTAssertEqual(copies.count, keys.count)
        let names = copies.map {
            $0.lastPathComponent.folding(options: .caseInsensitive, locale: Locale(identifier: "en_US_POSIX"))
        }
        XCTAssertEqual(Set(names).count, keys.count)
        let exportedWidths = try copies.map { url -> Int in
            let source = try XCTUnwrap(CGImageSourceCreateWithURL(url as CFURL, nil))
            return try XCTUnwrap(CGImageSourceCreateImageAtIndex(source, 0, nil)).width
        }
        XCTAssertEqual(exportedWidths, widths, "case-insensitive volumes must retain each distinct source")
        let entries = try mappings(in: result)
        XCTAssertEqual(entries.map { $0.imageRef }, keys.map { ImageRef(kind: .variant, value: $0) })
        XCTAssertEqual(entries.map { $0.file }, copies.map { "source-images/\($0.lastPathComponent)" })
        XCTAssertEqual(entries.map { $0.width }, exportedWidths)
    }

    func testSymbolicLinkSourceIsMaterializedAsAnIndependentPNG() async throws {
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let original = directory.appendingPathComponent("original.png")
        let link = directory.appendingPathComponent("linked.png")
        try writeImage(to: original, width: 40)
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: original)
        let expected = try Data(contentsOf: original)
        var project = ProjectDocument.empty()
        project.images = [asset(at: link, width: 40)]

        let result = try await ExportRenderer().exportPackage(
            project: project, config: config, to: directory.appendingPathComponent("export"))
        let copy = try XCTUnwrap(result.sourceImageCopies?.first)
        let values = try copy.resourceValues(forKeys: [.isSymbolicLinkKey, .isRegularFileKey])
        XCTAssertEqual(values.isSymbolicLink, false)
        XCTAssertEqual(values.isRegularFile, true)
        try FileManager.default.removeItem(at: original)
        XCTAssertEqual(try Data(contentsOf: copy), expected,
                       "the exported package must remain readable after the original is removed")
        XCTAssertEqual(try mappings(in: result), [SourceMapping(
            imageRef: ImageRef(kind: .role, value: "source"),
            file: "source-images/source.png", width: 40, height: 24)])
    }

    func testSourceImageMappingUsesCopiedPNGDimensionsInsteadOfStaleAssetMetadata() async throws {
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let sourceURL = directory.appendingPathComponent("input.png")
        try writeImage(to: sourceURL, width: 40)
        var staleAsset = asset(at: sourceURL, width: 400)
        staleAsset.height = 240
        var project = ProjectDocument.empty()
        project.images = [staleAsset]

        let result = try await ExportRenderer().exportPackage(
            project: project, config: config, to: directory.appendingPathComponent("export"))

        XCTAssertEqual(try mappings(in: result), [SourceMapping(
            imageRef: ImageRef(kind: .role, value: "source"),
            file: "source-images/source.png", width: 40, height: 24)])
    }

    func testBeforeAfterMappingsKeepEachImagesOwnDimensions() async throws {
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let before = directory.appendingPathComponent("old.png")
        let after = directory.appendingPathComponent("new.png")
        try writeImage(to: before, width: 40)
        try writeImage(to: after, width: 56)
        var beforeAsset = asset(at: before, width: 40)
        beforeAsset.role = .before
        var afterAsset = asset(at: after, width: 56)
        afterAsset.role = .after
        var project = ProjectDocument.empty(mode: .beforeAfter)
        project.images = [beforeAsset, afterAsset]

        let result = try await ExportRenderer().exportPackage(
            project: project, config: config, to: directory.appendingPathComponent("export"))

        XCTAssertEqual(try mappings(in: result), [
            SourceMapping(imageRef: ImageRef(kind: .role, value: "before"),
                          file: "source-images/before.png", width: 40, height: 24),
            SourceMapping(imageRef: ImageRef(kind: .role, value: "after"),
                          file: "source-images/after.png", width: 56, height: 24)
        ])
    }

    func testVariantMappingsRetainJapaneseKeysAfterSanitizingAndCollisionRenaming() async throws {
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let keys = ["日本語", "日本語 Web", "日本語/Web", "日本語-Web"]
        let names = ["variant-日本語.png", "variant-日本語-Web.png",
                     "variant-日本語-Web-2.png", "variant-日本語-Web-3.png"]
        var project = ProjectDocument.empty(mode: .variants)
        for (index, key) in keys.enumerated() {
            let sourceURL = directory.appendingPathComponent("input-\(index).png")
            try writeImage(to: sourceURL, width: 32 + index * 8)
            project.images.append(asset(at: sourceURL, width: 32 + index * 8, variantKey: key))
        }

        let result = try await ExportRenderer().exportPackage(
            project: project, config: config, to: directory.appendingPathComponent("export"))

        let entries = try mappings(in: result)
        XCTAssertEqual(entries.map { $0.imageRef }, keys.map { ImageRef(kind: .variant, value: $0) })
        XCTAssertEqual(entries.map { $0.file }, names.map { "source-images/\($0)" })
        XCTAssertEqual(entries.map { $0.width }, [32, 40, 48, 56])
        XCTAssertEqual(result.sourceImageCopies?.map { $0.lastPathComponent }, names)
    }

    func testSourceImageMappingsOmitMissingAndUnreadableCopies() async throws {
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let good = directory.appendingPathComponent("good.png")
        let missing = directory.appendingPathComponent("missing.png")
        let unreadable = directory.appendingPathComponent("invalid.png")
        try writeImage(to: good, width: 40)
        try Data("not a PNG".utf8).write(to: unreadable)
        var project = ProjectDocument.empty(mode: .variants)
        project.images = [asset(at: good, width: 40, variantKey: "available"),
                          asset(at: missing, width: 48, variantKey: "missing"),
                          asset(at: unreadable, width: 56, variantKey: "invalid")]

        let result = try await ExportRenderer().exportPackage(
            project: project, config: config, to: directory.appendingPathComponent("export"))

        XCTAssertEqual(result.sourceImageCopies?.count, 1)
        XCTAssertEqual(try mappings(in: result), [SourceMapping(
            imageRef: ImageRef(kind: .variant, value: "available"),
            file: "source-images/variant-available.png", width: 40, height: 24)])
    }

    func testSourceImageMappingsAreExplicitlyEmptyWhenCopiesAreDisabled() async throws {
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let sourceURL = directory.appendingPathComponent("input.png")
        try writeImage(to: sourceURL, width: 40)
        var project = ProjectDocument.empty()
        project.images = [asset(at: sourceURL, width: 40)]
        var noCopies = config
        noCopies.includeSourceImages = false

        let result = try await ExportRenderer().exportPackage(
            project: project, config: noCopies, to: directory.appendingPathComponent("export"))

        XCTAssertEqual(try mappings(in: result), [])
        XCTAssertNil(result.sourceImageCopies)
        XCTAssertFalse(FileManager.default.fileExists(
            atPath: result.folderURL.appendingPathComponent("source-images").path))
    }

    func testSourceImageMappingsAreExplicitlyEmptyWhenEverySourceIsMissing() async throws {
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        var project = ProjectDocument.empty()
        project.images = [asset(at: directory.appendingPathComponent("missing.png"), width: 40)]

        let result = try await ExportRenderer().exportPackage(
            project: project, config: config, to: directory.appendingPathComponent("export"))

        XCTAssertEqual(try mappings(in: result), [])
        XCTAssertNil(result.sourceImageCopies)
    }

    func testSingleMappingsUseCanonicalSourceWhileKeepingOtherCopies() async throws {
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let first = directory.appendingPathComponent("first.png")
        let duplicate = directory.appendingPathComponent("duplicate.png")
        let extra = directory.appendingPathComponent("extra.png")
        try writeImage(to: first, width: 40)
        try writeImage(to: duplicate, width: 48)
        try writeImage(to: extra, width: 56)
        var extraAsset = asset(at: extra, width: 56)
        extraAsset.role = .before
        var project = ProjectDocument.empty()
        project.images = [asset(at: first, width: 40, variantKey: "old-panel"),
                          asset(at: duplicate, width: 48), extraAsset]

        let result = try await ExportRenderer().exportPackage(
            project: project, config: config, to: directory.appendingPathComponent("export"))

        XCTAssertEqual(result.sourceImageCopies?.count, 3, "既存の追加画像コピーは失わない")
        XCTAssertEqual(try mappings(in: result), [SourceMapping(
            imageRef: ImageRef(kind: .role, value: "source"),
            file: "source-images/variant-old-panel.png", width: 40, height: 24)])
    }

    func testSingleMappingMatchesFirstAssetFallbackWhenSourceRoleIsAbsent() async throws {
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let imageURL = directory.appendingPathComponent("input.png")
        try writeImage(to: imageURL, width: 40)
        var fallback = asset(at: imageURL, width: 40)
        fallback.role = .after
        var project = ProjectDocument.empty()
        project.images = [fallback]

        let result = try await ExportRenderer().exportPackage(
            project: project, config: config, to: directory.appendingPathComponent("export"))

        XCTAssertEqual(try mappings(in: result), [SourceMapping(
            imageRef: ImageRef(kind: .role, value: "source"),
            file: "source-images/after.png", width: 40, height: 24)],
            "singleの描画は先頭画像をsourceとして使うため、元assetのroleをそのまま出さない")
    }

    func testMissingCanonicalSourceDoesNotMapAnAvailableDuplicate() async throws {
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let duplicate = directory.appendingPathComponent("duplicate.png")
        try writeImage(to: duplicate, width: 48)
        var project = ProjectDocument.empty()
        project.images = [asset(at: directory.appendingPathComponent("missing.png"), width: 40),
                          asset(at: duplicate, width: 48)]

        let result = try await ExportRenderer().exportPackage(
            project: project, config: config, to: directory.appendingPathComponent("export"))

        XCTAssertEqual(result.sourceImageCopies?.count, 1)
        XCTAssertEqual(try mappings(in: result), [],
                       "後続コピーがsource.pngと命名されても、描画で選んだ欠落画像の代わりにしない")
    }

    func testBeforeAfterMappingsIgnoreExtraRolesAndMissingFirstRoleDuplicates() async throws {
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let extra = directory.appendingPathComponent("extra.png")
        let duplicate = directory.appendingPathComponent("duplicate-before.png")
        let after = directory.appendingPathComponent("after.png")
        try writeImage(to: extra, width: 32)
        try writeImage(to: duplicate, width: 48)
        try writeImage(to: after, width: 56)
        var missingBefore = asset(at: directory.appendingPathComponent("missing.png"), width: 40)
        missingBefore.role = .before
        var duplicateBefore = asset(at: duplicate, width: 48)
        duplicateBefore.role = .before
        var afterAsset = asset(at: after, width: 56)
        afterAsset.role = .after
        var project = ProjectDocument.empty(mode: .beforeAfter)
        project.images = [asset(at: extra, width: 32), missingBefore, duplicateBefore, afterAsset]

        let result = try await ExportRenderer().exportPackage(
            project: project, config: config, to: directory.appendingPathComponent("export"))

        XCTAssertEqual(result.sourceImageCopies?.count, 3)
        XCTAssertEqual(try mappings(in: result), [SourceMapping(
            imageRef: ImageRef(kind: .role, value: "after"),
            file: "source-images/after.png", width: 56, height: 24)])
    }

    func testVariantMappingsDoNotChooseBetweenDuplicatePanelKeys() async throws {
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        var project = ProjectDocument.empty(mode: .variants)
        for (index, key) in ["web", "web", "app"].enumerated() {
            let url = directory.appendingPathComponent("input-\(index).png")
            let width = 40 + index * 8
            try writeImage(to: url, width: width)
            project.images.append(asset(at: url, width: width, variantKey: key))
        }

        let result = try await ExportRenderer().exportPackage(
            project: project, config: config, to: directory.appendingPathComponent("export"))

        XCTAssertEqual(result.sourceImageCopies?.count, 3)
        XCTAssertEqual(try mappings(in: result), [SourceMapping(
            imageRef: ImageRef(kind: .variant, value: "app"),
            file: "source-images/variant-app.png", width: 56, height: 24)])
    }

    func testExistingOutputSymlinkIsReplacedWithoutChangingItsTarget() async throws {
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let sourceURL = directory.appendingPathComponent("original.png")
        try writeImage(to: sourceURL, width: 40)
        let original = try Data(contentsOf: sourceURL)
        let outputDirectory = directory.appendingPathComponent("export")
        try FileManager.default.createDirectory(at: outputDirectory, withIntermediateDirectories: true)
        let outputImage = outputDirectory.appendingPathComponent("annotated.png")
        try FileManager.default.createSymbolicLink(at: outputImage, withDestinationURL: sourceURL)
        var project = ProjectDocument.empty()
        project.images = [asset(at: sourceURL, width: 40)]

        _ = try await ExportRenderer().exportPackage(project: project, config: config, to: outputDirectory)

        XCTAssertEqual(try Data(contentsOf: sourceURL), original,
                       "replacing a previous export must not overwrite a linked source image")
        let values = try outputImage.resourceValues(forKeys: [.isSymbolicLinkKey, .isRegularFileKey])
        XCTAssertEqual(values.isSymbolicLink, false)
        XCTAssertEqual(values.isRegularFile, true)
        let source = try XCTUnwrap(CGImageSourceCreateWithURL(outputImage as CFURL, nil))
        XCTAssertEqual(CGImageSourceGetType(source) as String?, UTType.png.identifier)
    }

    func testPixelDiffKeepsRequestedWidthDespiteFloatingPointRounding() async throws {
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let before = directory.appendingPathComponent("before.png")
        let after = directory.appendingPathComponent("after.png")
        try writeImage(to: before, width: 38)
        try writeImage(to: after, width: 39)
        var beforeAsset = asset(at: before, width: 38)
        beforeAsset.role = .before
        var afterAsset = asset(at: after, width: 39)
        afterAsset.role = .after
        var project = ProjectDocument.empty(mode: .beforeAfter)
        project.images = [beforeAsset, afterAsset]
        var pixelConfig = config
        pixelConfig.template = .pixelDiff

        let image = try await ExportRenderer().renderImage(project: project, config: pixelConfig)
        XCTAssertEqual(image.width, 320)
        XCTAssertEqual(image.height, 99)
    }
}
