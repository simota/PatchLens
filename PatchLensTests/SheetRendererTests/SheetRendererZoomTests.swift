import XCTest
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers
@testable import PatchLens

/// SheetRenderer の shape 分岐と Zoomed Details セクションのリグレッションテスト（docs/spec/05 / 09）。
final class SheetRendererZoomTests: XCTestCase {

    // MARK: - Fixture helpers (same approach as SheetRendererTests)

    private func makeFixturePNG(width: Int, height: Int) throws -> URL {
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
            .appendingPathComponent("zoom-fixture-\(width)x\(height)-\(UUID().uuidString).png")
        let dest = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil)!
        CGImageDestinationAddImage(dest, image, nil)
        guard CGImageDestinationFinalize(dest) else { throw NSError(domain: "fixture", code: 1) }
        return url
    }

    /// rect / arrow / text 各 1 件 + zoomInset 1 件を含むプロジェクトを構築する。
    private func sampleProjectWithAllShapes(imagePath: String) -> ProjectDocument {
        var project = ProjectDocument.empty()
        project.title = "Shape + Zoom Test"
        project.goal  = "Verify all shape branches and zoom section"
        project.images = [
            ImageAsset(id: "src", role: .source, path: imagePath,
                       width: 800, height: 600, scale: 1.0, alignmentOffset: nil)
        ]
        project.annotations = [
            // rect
            Annotation(
                id: "A1", type: .spacing, mode: .single,
                targetRect: RectValue(x: 50, y: 60, width: 200, height: 80),
                beforeRect: nil, afterRect: nil, callout: nil,
                instruction: "Move button down 8px.",
                before: nil, after: nil, priority: .high,
                classification: nil, doNotChange: false, tags: [], status: .confirmed,
                shape: .rect
            ),
            // arrow
            Annotation(
                id: "A2", type: .note, mode: .single,
                targetRect: RectValue(x: 100, y: 100, width: 100, height: 100),
                beforeRect: nil, afterRect: nil,
                callout: Callout(
                    labelPosition: PointValue(x: 100, y: 100),
                    arrowStart:    PointValue(x: 100, y: 100),
                    arrowEnd:      PointValue(x: 200, y: 200)
                ),
                instruction: "Arrow to target.",
                before: nil, after: nil, priority: .medium,
                classification: nil, doNotChange: false, tags: [], status: .confirmed,
                shape: .arrow
            ),
            // text
            Annotation(
                id: "A3", type: .note, mode: .single,
                targetRect: RectValue(x: 300, y: 250, width: 4, height: 4),
                beforeRect: nil, afterRect: nil, callout: nil,
                instruction: "Label here.",
                before: nil, after: nil, priority: .low,
                classification: nil, doNotChange: false, tags: [], status: .confirmed,
                shape: .text
            ),
            // move (source + destination ghost + arrow)
            Annotation(
                id: "A4", type: .move, mode: .single,
                targetRect: RectValue(x: 80, y: 400, width: 160, height: 44),
                beforeRect: nil, afterRect: nil, callout: nil,
                instruction: "Move into header.",
                before: nil, after: nil, priority: .high,
                classification: nil, doNotChange: false, tags: [], status: .confirmed,
                shape: .rect,
                destinationRect: RectValue(x: 500, y: 120, width: 160, height: 44),
                destinationAnchor: nil,
                moveDelta: MoveDelta(dx: 420, dy: -280)
            )
        ]
        // zoomInset with a valid crop rect (sub-region of 800×600 image)
        project.zoomInsets = [
            ZoomInset(
                id: "Z1", annotationId: "A1",
                title: "Close-up",
                beforeCropRect: nil,
                afterCropRect: RectValue(x: 50, y: 60, width: 200, height: 80),
                magnification: 2.5,
                caption: "Button area"
            )
        ]
        return project
    }

    // MARK: - render succeeds with all shape types + zoomInset

    func testSheetRenderer_AllShapes_RendersSuccessfully() throws {
        let url = try makeFixturePNG(width: 800, height: 600)
        let project = sampleProjectWithAllShapes(imagePath: url.path)
        var config = ExportConfig.default
        config.outputWidth = 1440

        let imgSource = CGImageSourceCreateWithURL(url as CFURL, nil)!
        let sourceImage = CGImageSourceCreateImageAtIndex(imgSource, 0, nil)!
        let screenshot = SheetRenderer.AnnotatedScreenshot(
            image: sourceImage,
            imageSize: CGSize(width: sourceImage.width, height: sourceImage.height)
        )

        let result = SheetRenderer().render(project: project, config: config, screenshot: screenshot)

        let expectedWidth = Int((Double(config.outputWidth) * config.outputScale).rounded())
        XCTAssertNotNil(result, "render must succeed with rect + arrow + text annotations and a zoomInset")
        XCTAssertEqual(result?.width, expectedWidth, "pixel width must equal round(outputWidth * outputScale)")
        XCTAssertGreaterThan(result?.height ?? 0, 0, "output height must be positive")
    }

    // MARK: - includeZoomedDetails=true produces taller output than includeZoomedDetails=false

    func testSheetRenderer_ZoomedDetails_AddsHeight() throws {
        let url = try makeFixturePNG(width: 800, height: 600)
        let project = sampleProjectWithAllShapes(imagePath: url.path)

        let imgSource = CGImageSourceCreateWithURL(url as CFURL, nil)!
        let sourceImage = CGImageSourceCreateImageAtIndex(imgSource, 0, nil)!
        let imageSize = CGSize(width: sourceImage.width, height: sourceImage.height)

        var configWith = ExportConfig.default
        configWith.outputWidth = 1440
        configWith.includeZoomedDetails = true
        let screenshotWith = SheetRenderer.AnnotatedScreenshot(image: sourceImage, imageSize: imageSize)
        let resultWith = SheetRenderer().render(project: project, config: configWith, screenshot: screenshotWith)

        var configWithout = ExportConfig.default
        configWithout.outputWidth = 1440
        configWithout.includeZoomedDetails = false
        let screenshotWithout = SheetRenderer.AnnotatedScreenshot(image: sourceImage, imageSize: imageSize)
        let resultWithout = SheetRenderer().render(project: project, config: configWithout, screenshot: screenshotWithout)

        XCTAssertNotNil(resultWith)
        XCTAssertNotNil(resultWithout)
        XCTAssertGreaterThan(
            resultWith?.height ?? 0,
            resultWithout?.height ?? 0,
            "includeZoomedDetails=true must produce taller output than false when a zoomInset is present"
        )
    }

    // MARK: - includeZoomedDetails=true but nil image → no extra height (section skipped)

    func testSheetRenderer_ZoomedDetails_NilImage_NoExtraHeight() throws {
        let url = try makeFixturePNG(width: 800, height: 600)
        let project = sampleProjectWithAllShapes(imagePath: url.path)
        var config = ExportConfig.default
        config.outputWidth = 1440
        config.includeZoomedDetails = true

        // nil image → zoomInsetsToRender returns [] → no Zoomed Details section
        let screenshotNil     = SheetRenderer.AnnotatedScreenshot(image: nil,          imageSize: CGSize(width: 800, height: 600))
        // non-nil image + includeZoomedDetails=false → also no section
        let imgSource = CGImageSourceCreateWithURL(url as CFURL, nil)!
        let sourceImage = CGImageSourceCreateImageAtIndex(imgSource, 0, nil)!
        var configFalse = config
        configFalse.includeZoomedDetails = false
        let screenshotFalse = SheetRenderer.AnnotatedScreenshot(image: sourceImage, imageSize: CGSize(width: 800, height: 600))

        let resultNilImg  = SheetRenderer().render(project: project, config: config,      screenshot: screenshotNil)
        let resultFalse   = SheetRenderer().render(project: project, config: configFalse, screenshot: screenshotFalse)

        XCTAssertNotNil(resultNilImg)
        XCTAssertNotNil(resultFalse)
        // Both skip the Zoomed Details section → same height
        XCTAssertEqual(
            resultNilImg?.height ?? -1,
            resultFalse?.height  ?? -2,
            "nil source image and includeZoomedDetails=false must produce the same height (both skip zoom section)"
        )
    }
    func testZoomCropIntersectsAllImageEdgesWithoutShiftingTheRequestedRegion() throws {
        let size = CGSize(width: 100, height: 80)
        XCTAssertEqual(SheetRenderer.clippedZoomCrop(
            RectValue(x: -20, y: -10, width: 30, height: 25), imageSize: size),
            CGRect(x: 0, y: 0, width: 10, height: 15))
        XCTAssertEqual(SheetRenderer.clippedZoomCrop(
            RectValue(x: 90, y: 70, width: 30, height: 25), imageSize: size),
            CGRect(x: 90, y: 70, width: 10, height: 10))
        XCTAssertNil(SheetRenderer.clippedZoomCrop(
            RectValue(x: -30, y: 0, width: 20, height: 25), imageSize: size))
        XCTAssertNil(SheetRenderer.clippedZoomCrop(
            RectValue(x: 100, y: 0, width: 20, height: 25), imageSize: size))
    }

    func testZoomInsetsForExcludedCandidateAndMissingAnnotationsAreNotRendered() throws {
        let url = try makeFixturePNG(width: 800, height: 600)
        defer { try? FileManager.default.removeItem(at: url) }
        var project = sampleProjectWithAllShapes(imagePath: url.path)
        let source = try XCTUnwrap(CGImageSourceCreateWithURL(url as CFURL, nil))
        let image = try XCTUnwrap(CGImageSourceCreateImageAtIndex(source, 0, nil))
        let screenshot = SheetRenderer.AnnotatedScreenshot(image: image, imageSize: CGSize(width: 800, height: 600))
        var config = ExportConfig.default
        config.includeZoomedDetails = true
        let renderer = SheetRenderer()
        XCTAssertEqual(renderer.zoomInsetsToRender(project: project, screenshot: screenshot, config: config).count, 1)
        project.annotations[0].status = .ignored
        XCTAssertTrue(renderer.zoomInsetsToRender(project: project, screenshot: screenshot, config: config).isEmpty)
        project.annotations[0].status = .candidate
        XCTAssertTrue(renderer.zoomInsetsToRender(project: project, screenshot: screenshot, config: config).isEmpty)
        project.annotations.removeFirst()
        XCTAssertTrue(renderer.zoomInsetsToRender(project: project, screenshot: screenshot, config: config).isEmpty)
    }

}
