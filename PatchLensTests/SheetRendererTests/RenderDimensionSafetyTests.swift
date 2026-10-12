import XCTest
import CoreGraphics
@testable import PatchLens

final class RenderDimensionSafetyTests: XCTestCase {
    private let renderer = SheetRenderer()

    func testBitmapContextRejectsInvalidAndOverflowingDimensions() {
        XCTAssertNil(renderer.makeFlippedContext(width: 0, height: 20))
        XCTAssertNil(renderer.makeFlippedContext(width: 20, height: -1))
        XCTAssertNil(renderer.makeFlippedContext(width: Int.max, height: 20))
        for device in [CGFloat.nan, .infinity, -.infinity, .greatestFiniteMagnitude, 0, -1] {
            XCTAssertNil(renderer.makeFlippedContext(width: 20, height: 20, device: device))
        }
    }

    func testExtremeLogicalWidthIsClampedBeforeTextLayout() throws {
        var config = ExportConfig.default
        config.outputWidth = Int.max
        config.outputScale = 1
        config.includeZoomedDetails = false
        let screenshot = SheetRenderer.AnnotatedScreenshot(image: nil, imageSize: .zero)
        let agent = try XCTUnwrap(renderer.render(project: .empty(), config: config, screenshot: screenshot))
        let human = try XCTUnwrap(renderer.renderHumanReadable(project: .empty(), config: config, screenshot: screenshot))
        for image in [agent, human] {
            XCTAssertLessThanOrEqual(max(image.width, image.height), 8000)
            XCTAssertGreaterThan(image.width, 0)
        }
    }

    func testNonpositiveScaleFallbackStillClampsTallSheets() throws {
        var config = ExportConfig.default
        config.outputWidth = 200
        config.outputScale = 0
        config.includeZoomedDetails = false
        let screenshot = SheetRenderer.AnnotatedScreenshot(
            image: nil, imageSize: CGSize(width: 10, height: 20_000))
        let agent = try XCTUnwrap(renderer.render(project: .empty(), config: config, screenshot: screenshot))
        let human = try XCTUnwrap(renderer.renderHumanReadable(project: .empty(), config: config, screenshot: screenshot))
        for image in [agent, human] {
            XCTAssertLessThanOrEqual(max(image.width, image.height), 8000)
        }
    }

    func testUnrepresentableLayoutHeightFailsWithoutIntegerConversionTrap() {
        var config = ExportConfig.default
        config.outputWidth = 200
        let screenshot = SheetRenderer.AnnotatedScreenshot(
            image: nil, imageSize: CGSize(width: 1, height: CGFloat.greatestFiniteMagnitude))
        XCTAssertNil(renderer.render(project: .empty(), config: config, screenshot: screenshot))
        XCTAssertNil(renderer.renderHumanReadable(project: .empty(), config: config, screenshot: screenshot))
    }

    func testNonfiniteScaleFailsBeforeRendering() {
        let screenshot = SheetRenderer.AnnotatedScreenshot(image: nil, imageSize: .zero)
        for scale in [Double.nan, .infinity, -.infinity] {
            var config = ExportConfig.default
            config.outputScale = scale
            XCTAssertNil(renderer.render(project: .empty(), config: config, screenshot: screenshot))
            XCTAssertNil(renderer.renderHumanReadable(project: .empty(), config: config, screenshot: screenshot))
        }
    }
}
