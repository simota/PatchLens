import XCTest
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers
@testable import PatchLens

/// SheetRenderer の Correspondence 描画テスト（docs/spec/17）。
/// variants モードで 2 パネルを持つプロジェクトで non-nil CGImage が返ることを検証する。
final class SheetRendererCorrespondenceTests: XCTestCase {

    // MARK: - Fixture helpers

    private func makeFixturePNG(width: Int, height: Int, color: CGColor) throws -> (url: URL, image: CGImage) {
        let cs = CGColorSpace(name: CGColorSpace.sRGB)!
        let ctx = CGContext(data: nil, width: width, height: height,
                            bitsPerComponent: 8, bytesPerRow: 0, space: cs,
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.setFillColor(color)
        ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
        let image = ctx.makeImage()!
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("corr-fixture-\(width)x\(height)-\(UUID().uuidString).png")
        let dest = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil)!
        CGImageDestinationAddImage(dest, image, nil)
        guard CGImageDestinationFinalize(dest) else { throw NSError(domain: "fixture", code: 1) }
        return (url, image)
    }

    /// variants モードの Web/App correspondence プロジェクト。
    private func sampleProject(webPath: String, appPath: String) -> ProjectDocument {
        var project = ProjectDocument.empty()
        project.title = "Correspondence Test"
        project.mode  = .variants
        project.images = [
            ImageAsset(id: "web", role: .source, path: webPath,
                       width: 1440, height: 900, scale: 2.0, alignmentOffset: nil,
                       variant: VariantRef(key: "web", label: "Web")),
            ImageAsset(id: "app", role: .source, path: appPath,
                       width: 390, height: 844, scale: 3.0, alignmentOffset: nil,
                       variant: VariantRef(key: "app", label: "App"))
        ]
        project.correspondences = [
            Correspondence(
                id: "C1",
                reference: CorrespondenceEndpoint(
                    imageRef: ImageRef(kind: .variant, value: "web"),
                    rect: RectValue(x: 640, y: 120, width: 360, height: 48)
                ),
                target: CorrespondenceEndpoint(
                    imageRef: ImageRef(kind: .variant, value: "app"),
                    rect: RectValue(x: 32, y: 400, width: 300, height: 48)
                ),
                parity: .missing,
                instruction: "Add filter chips to App.",
                priority: .high
            )
        ]
        return project
    }

    // MARK: - SheetRenderer: correspondence 付き variants プロジェクトで non-nil CGImage を返す

    func testSheetRendererCorrespondence_ReturnsNonNilImage() throws {
        let blue  = CGColor(red: 0.2, green: 0.5, blue: 0.9, alpha: 1)
        let green = CGColor(red: 0.2, green: 0.8, blue: 0.4, alpha: 1)
        let (webURL, webImage) = try makeFixturePNG(width: 1440, height: 900, color: blue)
        let (appURL, appImage) = try makeFixturePNG(width: 390,  height: 844, color: green)
        defer {
            try? FileManager.default.removeItem(at: webURL)
            try? FileManager.default.removeItem(at: appURL)
        }

        let project = sampleProject(webPath: webURL.path, appPath: appURL.path)
        let config  = ExportConfig.default
        let screenshot = SheetRenderer.AnnotatedScreenshot(
            image: nil, imageSize: .zero,
            variantImages: [
                (asset: project.images[0], image: webImage),
                (asset: project.images[1], image: appImage)
            ]
        )

        let result = SheetRenderer().render(project: project, config: config, screenshot: screenshot)
        XCTAssertNotNil(result, "correspondence 付き variants プロジェクトで CGImage が返ること")
    }

    // MARK: - SheetRenderer: correspondence が空でも non-nil CGImage を返す（既存動作の維持）

    func testSheetRendererCorrespondence_EmptyCorrespondences_ReturnsNonNilImage() throws {
        let blue  = CGColor(red: 0.2, green: 0.5, blue: 0.9, alpha: 1)
        let green = CGColor(red: 0.2, green: 0.8, blue: 0.4, alpha: 1)
        let (webURL, webImage) = try makeFixturePNG(width: 1440, height: 900, color: blue)
        let (appURL, appImage) = try makeFixturePNG(width: 390,  height: 844, color: green)
        defer {
            try? FileManager.default.removeItem(at: webURL)
            try? FileManager.default.removeItem(at: appURL)
        }

        var project = sampleProject(webPath: webURL.path, appPath: appURL.path)
        project.correspondences = []

        let config  = ExportConfig.default
        let screenshot = SheetRenderer.AnnotatedScreenshot(
            image: nil, imageSize: .zero,
            variantImages: [
                (asset: project.images[0], image: webImage),
                (asset: project.images[1], image: appImage)
            ]
        )

        let result = SheetRenderer().render(project: project, config: config, screenshot: screenshot)
        XCTAssertNotNil(result, "correspondence が空でも CGImage が返ること（既存動作の維持）")
    }
}
