import XCTest
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers
@testable import PatchLens

/// SheetRenderer の variants モード分岐テスト（docs/spec/16）。
final class SheetRendererVariantsTests: XCTestCase {

    // MARK: - Fixture helpers

    private func makeFixturePNG(width: Int, height: Int) throws -> (url: URL, image: CGImage) {
        let cs = CGColorSpace(name: CGColorSpace.sRGB)!
        let ctx = CGContext(
            data: nil, width: width, height: height,
            bitsPerComponent: 8, bytesPerRow: 0, space: cs,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        )!
        ctx.setFillColor(CGColor(red: 0.3, green: 0.6, blue: 0.8, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
        let image = ctx.makeImage()!
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("variant-fixture-\(width)x\(height)-\(UUID().uuidString).png")
        let dest = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil)!
        CGImageDestinationAddImage(dest, image, nil)
        guard CGImageDestinationFinalize(dest) else { throw NSError(domain: "fixture", code: 1) }
        return (url, image)
    }

    /// Web + App の 2 パネル variants プロジェクトを構築する。
    private func sampleVariantsProject(webPath: String, appPath: String) -> ProjectDocument {
        var project = ProjectDocument.empty()
        project.title = "Variants Test"
        project.goal  = "CTA alignment across Web and App"
        project.mode  = .variants
        project.images = [
            ImageAsset(id: "web", role: .source, path: webPath,
                       width: 1440, height: 900, scale: 2.0, alignmentOffset: nil,
                       variant: VariantRef(key: "web", label: "Web")),
            ImageAsset(id: "app", role: .source, path: appPath,
                       width: 390, height: 844, scale: 3.0, alignmentOffset: nil,
                       variant: VariantRef(key: "app", label: "App"))
        ]
        project.annotations = [
            Annotation(
                id: "A1", type: .layout, mode: .variants,
                targetRect: nil, beforeRect: nil, afterRect: nil, callout: nil,
                instruction: "Make the primary CTA full-width.",
                before: nil, after: nil, priority: .high,
                classification: nil, doNotChange: false, tags: [], status: .confirmed,
                variantRects: [
                    VariantRect(variantKey: "web", rect: RectValue(x: 640, y: 120, width: 420, height: 56)),
                    VariantRect(variantKey: "app", rect: RectValue(x: 32, y: 700, width: 326, height: 56))
                ],
                variantInstructions: [
                    VariantInstruction(variantKey: "web", instruction: "Full-width within the 720px form column."),
                    VariantInstruction(variantKey: "app", instruction: "Full-bleed with 16px side margins.")
                ]
            ),
            Annotation(
                id: "A2", type: .constraint, mode: .variants,
                targetRect: nil, beforeRect: nil, afterRect: nil, callout: nil,
                instruction: "Do not change the brand logo on either platform.",
                before: nil, after: nil, priority: .high,
                classification: nil, doNotChange: true, tags: [], status: .confirmed,
                variantRects: [
                    VariantRect(variantKey: "web", rect: RectValue(x: 48, y: 32, width: 160, height: 48)),
                    VariantRect(variantKey: "app", rect: RectValue(x: 32, y: 96, width: 80, height: 32))
                ]
            )
        ]
        return project
    }

    // MARK: - SheetRenderer.render: variants モードで CGImage が返る

    /// variants モードで SheetRenderer.render が non-nil の CGImage を返すこと。
    func testSheetRendererVariants_ReturnsNonNilImage() throws {
        let (webURL, webImage) = try makeFixturePNG(width: 1440, height: 900)
        let (appURL, appImage) = try makeFixturePNG(width: 390, height: 844)
        let project = sampleVariantsProject(webPath: webURL.path, appPath: appURL.path)

        let screenshot = SheetRenderer.AnnotatedScreenshot(
            image: nil,
            imageSize: .zero,
            variantImages: [
                (asset: project.images[0], image: webImage),
                (asset: project.images[1], image: appImage)
            ]
        )
        let result = SheetRenderer().render(project: project, config: .default, screenshot: screenshot)
        XCTAssertNotNil(result, "SheetRenderer.render must return a non-nil CGImage for variants mode")
    }

    /// variants モードでの出力幅が config.outputWidth * outputScale と一致すること。
    func testSheetRendererVariants_OutputWidthMatchesConfig() throws {
        let (webURL, webImage) = try makeFixturePNG(width: 1440, height: 900)
        let (appURL, appImage) = try makeFixturePNG(width: 390, height: 844)
        let project = sampleVariantsProject(webPath: webURL.path, appPath: appURL.path)
        var config = ExportConfig.default
        config.outputWidth = 1200
        config.outputScale = 1.0

        let screenshot = SheetRenderer.AnnotatedScreenshot(
            image: nil,
            imageSize: .zero,
            variantImages: [
                (asset: project.images[0], image: webImage),
                (asset: project.images[1], image: appImage)
            ]
        )
        let result = SheetRenderer().render(project: project, config: config, screenshot: screenshot)
        let img = try XCTUnwrap(result)
        let expectedWidth = Int((Double(config.outputWidth) * config.outputScale).rounded())
        XCTAssertEqual(img.width, expectedWidth,
                       "output width must equal round(outputWidth * outputScale) for variants mode")
    }

    /// variants 画像が空の場合でも render が crash せず nil を返さないこと（空 variantImages は single 扱い）。
    func testSheetRendererVariants_EmptyVariantImages_DoesNotCrash() throws {
        let (_, webImage) = try makeFixturePNG(width: 800, height: 600)
        var project = ProjectDocument.empty()
        project.mode = .variants
        let screenshot = SheetRenderer.AnnotatedScreenshot(
            image: webImage,
            imageSize: CGSize(width: 800, height: 600)
        )
        let result = SheetRenderer().render(project: project, config: .default, screenshot: screenshot)
        XCTAssertNotNil(result, "render must not return nil even when variantImages is empty")
    }
    func testDuplicateVariantKeysDoNotCrashImageOrZoomRendering() throws {
        let (url, image) = try makeFixturePNG(width: 120, height: 80)
        defer { try? FileManager.default.removeItem(at: url) }
        var project = sampleVariantsProject(webPath: url.path, appPath: url.path)
        project.images[1].variant = VariantRef(key: "web", label: "Duplicate Web")
        project.zoomInsets = [ZoomInset(
            id: "Z1", annotationId: "A1", title: "Detail", beforeCropRect: nil, afterCropRect: nil,
            variantCropRects: [VariantCropRect(variantKey: "web", cropRect: RectValue(x: 0, y: 0, width: 20, height: 20))],
            magnification: 2, caption: nil)]
        let screenshot = SheetRenderer.AnnotatedScreenshot(
            image: image, imageSize: CGSize(width: 120, height: 80),
            variantImages: project.images.map { (asset: $0, image: image) })
        var config = ExportConfig.default
        config.outputWidth = 600
        config.includeZoomedDetails = true
        XCTAssertNotNil(SheetRenderer().render(project: project, config: config, screenshot: screenshot))
    }

}
