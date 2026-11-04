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

    /// Multiple roles (before + after) must not interfere with each other.
    @MainActor
    func testLoadImage_DifferentRolesCoexist() async throws {
        let beforeURL = try makeFixturePNG(width: 800, height: 600,
                                           color: CGColor(red: 1, green: 0, blue: 0, alpha: 1))
        let afterURL = try makeFixturePNG(width: 400, height: 300,
                                          color: CGColor(red: 0, green: 1, blue: 0, alpha: 1))

        let vm = ProjectViewModel(project: .empty(mode: .beforeAfter))
        try await vm.loadImage(at: beforeURL, as: .before)
        try await vm.loadImage(at: afterURL, as: .after)

        XCTAssertEqual(vm.project.images.filter { $0.role == .before }.count, 1)
        XCTAssertEqual(vm.project.images.filter { $0.role == .after }.count, 1)
        XCTAssertEqual(vm.project.images.count, 2, "before and after must coexist as separate assets")
    }

    /// single → before/after の変換では、パネルに表示されなくなる旧 source を残さない。
    /// 残すと書き出しの画像寸法・倍率・source-images/ が、比較していない画像から決まる。
    @MainActor
    func testConvertingSingleToBeforeAfterDropsTheOldSource() async throws {
        let sourceURL = try makeFixturePNG(width: 800, height: 600,
                                           color: CGColor(red: 1, green: 0, blue: 0, alpha: 1))
        let beforeURL = try makeFixturePNG(width: 400, height: 300,
                                           color: CGColor(red: 0, green: 1, blue: 0, alpha: 1))
        let afterURL = try makeFixturePNG(width: 400, height: 300,
                                          color: CGColor(red: 0, green: 0, blue: 1, alpha: 1))

        let vm = ProjectViewModel()
        XCTAssertEqual(vm.project.mode, .single)
        try await vm.loadImage(at: sourceURL, as: .source)
        try await vm.loadImage(at: beforeURL, as: .before)
        try await vm.loadImage(at: afterURL, as: .after)

        XCTAssertEqual(vm.project.mode, .beforeAfter)
        XCTAssertEqual(vm.project.images.map(\.role), [.before, .after])
        XCTAssertNil(vm.image(for: .source), "旧 source の画像キャッシュも引けない")

        // 画像取り込みは履歴にも適用されるため、Undo でも旧 source は戻らない。
        vm.undo()
        XCTAssertFalse(vm.project.images.contains { $0.role == .source })
    }

    /// 差し替え前の diff を新画像へ持ち越さず、Undo / Redo も新画像の入力状態を維持する。
    @MainActor
    func testReplacingComparisonImageClearsOldDiffsFromCurrentAndUndoRedoStates() async throws {
        let url = try makeFixturePNG(width: 80, height: 60, color: CGColor(gray: 0.5, alpha: 1))
        defer { try? FileManager.default.removeItem(at: url) }

        for role in [ImageAsset.Role.before, .after] {
            let vm = ProjectViewModel(project: .empty(mode: .beforeAfter))
            try await vm.loadImage(at: url, as: role)
            let rect = RectValue(x: 10, y: 10, width: 20, height: 20)
            vm.project.diffGroups = [
                DiffGroup(id: "D1", status: .candidate, beforeRect: rect, afterRect: rect,
                          diffPixels: 400, classification: "layout_changed", confidence: 1),
                DiffGroup(id: "D2", status: .ignored, beforeRect: rect, afterRect: rect,
                          diffPixels: 400, classification: "style_changed", confidence: 1)
            ]
            let accepted = try XCTUnwrap(vm.acceptDiffGroup(vm.project.diffGroups[0]))
            vm.updateInstruction("Keep the reviewed instruction", for: accepted.id)
            vm.commitUndoCheckpoint()
            vm.project.title = "Edited title"
            vm.commitUndoCheckpoint()
            vm.undo()
            XCTAssertTrue(vm.canUndo)
            XCTAssertTrue(vm.canRedo)

            // 同一 path でも画素が書き換わり得るので、画像取り込みごとに無効化する。
            try await vm.loadImage(at: url, as: role)
            XCTAssertTrue(vm.project.diffGroups.isEmpty)
            XCTAssertTrue(vm.project.annotations.contains { $0.id == accepted.id }, "編集済み注釈は維持する")
            XCTAssertTrue(vm.history.states.allSatisfy { $0.diffGroups.isEmpty })

            vm.undo()
            XCTAssertTrue(vm.project.diffGroups.isEmpty)
            vm.redo()
            XCTAssertTrue(vm.project.diffGroups.isEmpty)
            XCTAssertTrue(vm.project.annotations.contains { $0.id == accepted.id })
        }
    }
}
