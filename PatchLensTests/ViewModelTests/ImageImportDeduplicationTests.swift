import XCTest
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers
@testable import PatchLens

/// Regression test: re-importing an image for the same role must replace the prior asset,
/// keeping project.images and imageCache consistent (canvas vs export sync).
final class ImageImportDeduplicationTests: XCTestCase {

    // MARK: - Helpers

    private func makeFixturePNG(width: Int, height: Int, color: CGColor) throws -> URL {
        let cs = CGColorSpace(name: CGColorSpace.sRGB)!
        let ctx = CGContext(
            data: nil, width: width, height: height,
            bitsPerComponent: 8, bytesPerRow: 0, space: cs,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        )!
        ctx.setFillColor(color)
        ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
        let image = ctx.makeImage()!
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("dedup-fixture-\(width)x\(height)-\(UUID().uuidString).png")
        let dest = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil)!
        CGImageDestinationAddImage(dest, image, nil)
        guard CGImageDestinationFinalize(dest) else {
            throw NSError(domain: "fixture", code: 1)
        }
        return url
    }

    // MARK: - Deduplication: re-importing source replaces the prior asset

    /// (a) project.images contains exactly one .source asset after two imports,
    /// (b) it is the second (newest) one (path and dimensions match),
    /// (c) image(for: .source) returns the newest image (correct dimensions).
    @MainActor
    func testLoadImage_ReimportSource_ReplacesOldAsset() async throws {
        let firstURL  = try makeFixturePNG(width: 400, height: 300,
                                           color: CGColor(red: 1, green: 0, blue: 0, alpha: 1))
        let secondURL = try makeFixturePNG(width: 800, height: 600,
                                           color: CGColor(red: 0, green: 0, blue: 1, alpha: 1))

        let vm = ProjectViewModel()
        try await vm.loadImage(at: firstURL, as: .source)
        try await vm.loadImage(at: secondURL, as: .source)

        // (a) exactly one .source asset
        let sourceAssets = vm.project.images.filter { $0.role == .source }
        XCTAssertEqual(sourceAssets.count, 1, "project.images must contain exactly one .source asset")

        // (b) it is the second (newest) import
        let asset = try XCTUnwrap(sourceAssets.first)
        XCTAssertEqual(asset.path, secondURL.path, "stored asset path must be the second import")
        XCTAssertEqual(asset.width, 800, "stored asset width must match second import")
        XCTAssertEqual(asset.height, 600, "stored asset height must match second import")

        // (c) imageCache returns the newest image
        let cachedImage = vm.image(for: .source)
        XCTAssertNotNil(cachedImage, "image(for: .source) must return a non-nil CGImage")
        XCTAssertEqual(cachedImage?.width, 800, "cached image width must match the newest import")
        XCTAssertEqual(cachedImage?.height, 600, "cached image height must match the newest import")
    }

    /// Same invariant for .before and .after roles.
    @MainActor
    func testLoadImage_ReimportBefore_ReplacesOldAsset() async throws {
        let firstURL  = try makeFixturePNG(width: 200, height: 150,
                                           color: CGColor(red: 0.5, green: 0.5, blue: 0, alpha: 1))
        let secondURL = try makeFixturePNG(width: 640, height: 480,
                                           color: CGColor(red: 0, green: 0.5, blue: 0.5, alpha: 1))

        let vm = ProjectViewModel()
        try await vm.loadImage(at: firstURL, as: .before)
        try await vm.loadImage(at: secondURL, as: .before)

        let beforeAssets = vm.project.images.filter { $0.role == .before }
        XCTAssertEqual(beforeAssets.count, 1, "project.images must contain exactly one .before asset")

        let asset = try XCTUnwrap(beforeAssets.first)
        XCTAssertEqual(asset.path, secondURL.path)
        XCTAssertEqual(asset.width, 640)
        XCTAssertEqual(asset.height, 480)
    }

    /// Multiple roles (source + before) must not interfere with each other.
    @MainActor
    func testLoadImage_DifferentRolesCoexist() async throws {
        let sourceURL = try makeFixturePNG(width: 800, height: 600,
                                           color: CGColor(red: 1, green: 0, blue: 0, alpha: 1))
        let beforeURL = try makeFixturePNG(width: 400, height: 300,
                                           color: CGColor(red: 0, green: 1, blue: 0, alpha: 1))

        let vm = ProjectViewModel()
        try await vm.loadImage(at: sourceURL, as: .source)
        try await vm.loadImage(at: beforeURL, as: .before)

        XCTAssertEqual(vm.project.images.filter { $0.role == .source }.count, 1)
        XCTAssertEqual(vm.project.images.filter { $0.role == .before }.count, 1)
        XCTAssertEqual(vm.project.images.count, 2, "source and before must coexist as separate assets")
    }
}
