import XCTest
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers
@testable import PatchLens

/// `ProjectViewModel.exportPreviewMarkdown`（+ExportPreview.swift）が、無関係な body 再評価では
/// ソース画像を再デコードせず、project の実質的な変更があったときだけ再計算することを検証する。
@MainActor
final class ExportPreviewMarkdownCacheTests: XCTestCase {

    // MARK: - Helpers

    private func tempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("patchlens-export-preview-cache")
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func makeSolidPNG(at url: URL, width: Int, height: Int) throws {
        let ctx = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                            bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.setFillColor(CGColor(red: 0.2, green: 0.4, blue: 0.6, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
        let image = ctx.makeImage()!
        let dest = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil)!
        CGImageDestinationAddImage(dest, image, nil)
        XCTAssertTrue(CGImageDestinationFinalize(dest))
    }

    private func makeVM(sourceURL: URL) -> ProjectViewModel {
        let vm = ProjectViewModel()
        vm.newProject(mode: .single)
        vm.project.images = [
            ImageAsset(id: "src", role: .source, path: sourceURL.path, width: 200, height: 120, scale: 1, alignmentOffset: nil)
        ]
        vm.project.annotations = [
            Annotation(
                id: "A1", type: .copy, mode: .single,
                targetRect: RectValue(x: 10, y: 10, width: 40, height: 40), beforeRect: nil, afterRect: nil,
                callout: nil, instruction: "Original instruction", before: nil, after: nil,
                priority: .medium, classification: nil, doNotChange: false, tags: [], status: .confirmed
            )
        ]
        return vm
    }

    // MARK: - Tests

    func testRepeatedAccessDoesNotRedecode() throws {
        let dir = try tempDir()
        let sourceURL = dir.appendingPathComponent("source.png")
        try makeSolidPNG(at: sourceURL, width: 200, height: 120)
        let vm = makeVM(sourceURL: sourceURL)

        ExportRenderer.sourceImageDecodeCount = 0
        _ = vm.exportPreviewMarkdown
        _ = vm.exportPreviewMarkdown
        _ = vm.exportPreviewMarkdown
        XCTAssertEqual(ExportRenderer.sourceImageDecodeCount, 1,
                       "project が変わらない限り、繰り返しアクセスしてもソース画像のデコードは 1 回だけ")
    }

    func testAnnotationEditInvalidatesCacheAndUpdatesText() throws {
        let dir = try tempDir()
        let sourceURL = dir.appendingPathComponent("source.png")
        try makeSolidPNG(at: sourceURL, width: 200, height: 120)
        let vm = makeVM(sourceURL: sourceURL)

        ExportRenderer.sourceImageDecodeCount = 0
        let before = vm.exportPreviewMarkdown
        XCTAssertTrue(before.contains("Original instruction"))
        XCTAssertEqual(ExportRenderer.sourceImageDecodeCount, 1)

        vm.project.annotations[0].instruction = "Updated instruction"
        let after = vm.exportPreviewMarkdown
        XCTAssertTrue(after.contains("Updated instruction"), "注釈編集後はキャッシュが再計算されて新しい内容を返す")
        XCTAssertFalse(after.contains("Original instruction"))
        XCTAssertEqual(ExportRenderer.sourceImageDecodeCount, 2, "project 変更後の初回アクセスで再デコードが 1 回だけ走る")

        // 変更後も内容が同じなら再びキャッシュが効く。
        _ = vm.exportPreviewMarkdown
        XCTAssertEqual(ExportRenderer.sourceImageDecodeCount, 2, "内容に変化が無ければ再デコードしない")
    }
}
