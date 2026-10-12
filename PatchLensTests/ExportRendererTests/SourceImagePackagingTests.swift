import XCTest
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers
@testable import PatchLens

/// source-images/ が PNG の通常ファイルとして自己完結し、名前衝突で画像を失わないことを検証する。
final class SourceImagePackagingTests: XCTestCase {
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
