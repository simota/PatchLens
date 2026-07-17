import XCTest
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers
@testable import PatchLens

/// exportPackage は annotated.png（LLM 向け）/ human_annotated.png（人間向け）/ instructions.md・
/// annotations.json の寸法計算という 3 つの消費者がいるが、同じソース画像を 3 回デコードしていた
/// （resolveImageSize + prepareScreenshot×2）。1 回のデコードを使い回すよう直したことを検証する。
final class SourceImageDecodeCountTests: XCTestCase {

    private func tempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("patchlens-source-image-decode-count")
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func makeSolidPNG(at url: URL, width: Int, height: Int) throws {
        let ctx = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                            bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.setFillColor(CGColor(red: 0.3, green: 0.5, blue: 0.7, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
        let image = ctx.makeImage()!
        let dest = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil)!
        CGImageDestinationAddImage(dest, image, nil)
        XCTAssertTrue(CGImageDestinationFinalize(dest))
    }

    private func makeProject(sourceURL: URL) -> ProjectDocument {
        var project = ProjectDocument.empty()
        project.title = "Decode count"
        project.images = [
            ImageAsset(id: "src", role: .source, path: sourceURL.path, width: 200, height: 120, scale: 1, alignmentOffset: nil)
        ]
        project.annotations = [
            Annotation(
                id: "A1", type: .copy, mode: .single,
                targetRect: RectValue(x: 10, y: 10, width: 40, height: 40), beforeRect: nil, afterRect: nil,
                callout: nil, instruction: "Change this", before: nil, after: nil,
                priority: .medium, classification: nil, doNotChange: false, tags: [], status: .confirmed
            )
        ]
        // includeHumanReadable=true（既定）で human_annotated.png も合成させ、
        // その経路でも再デコードが起きないことを含めて検証する。
        project.exportConfig = .default
        return project
    }

    func testExportPackageDecodesSourceImageOnce() async throws {
        let dir = try tempDir()
        let sourceURL = dir.appendingPathComponent("source.png")
        try makeSolidPNG(at: sourceURL, width: 200, height: 120)
        let project = makeProject(sourceURL: sourceURL)
        let outDir = dir.appendingPathComponent("out")

        ExportRenderer.sourceImageDecodeCount = 0
        _ = try await ExportRenderer().exportPackage(project: project, config: project.exportConfig, to: outDir)
        XCTAssertEqual(ExportRenderer.sourceImageDecodeCount, 1,
                       "exportPackage はソース画像を 1 回だけデコードし、寸法計算と画像合成（LLM/人間向け）で使い回す")
    }
}
