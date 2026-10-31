import XCTest
import CoreGraphics
@testable import PatchLens

final class DiffEngineValidationTests: XCTestCase {
    func testInvalidOptionsThrowForFilteredAndRawComparisons() async throws {
        let image = try makeImage(gray: 0)
        let invalidValues: [(WritableKeyPath<DiffOptions, Double>, Double)] = [
            (\.cellSize, .nan), (\.cellSize, .infinity), (\.cellSize, 0),
            (\.minimumCellCoverage, .nan), (\.minimumCellCoverage, 1.1),
            (\.minimumDensity, -0.1), (\.minimumDensity, .infinity),
            (\.alphaThreshold, .nan), (\.alphaThreshold, 1.1),
            (\.colorThreshold, -1), (\.colorThreshold, .infinity),
            (\.minimumArea, .nan), (\.mergeDistance, -.infinity)
        ]
        for (keyPath, value) in invalidValues {
            var options = DiffOptions.default
            options[keyPath: keyPath] = value
            do {
                _ = try await DiffEngine().detectDiffs(before: image, after: image, options: options)
                XCTFail("Invalid options must throw before comparison")
            } catch PatchLensError.diffFailed {
                // Expected recoverable error, rather than an Int conversion trap or false no-diff.
            }
            XCTAssertThrowsError(try DiffEngine().rawChangedPixelRatio(before: image, after: image, options: options))
        }
    }

    func testFiniteCellLargerThanIntRangeCoversImageAsOneCell() async throws {
        let before = try makeImage(gray: 0)
        let after = try makeImage(gray: 1)
        var options = DiffOptions.default
        options.cellSize = 1e300

        let groups = try await DiffEngine().detectDiffs(before: before, after: after, options: options)

        let group = try XCTUnwrap(groups.first)
        XCTAssertEqual(groups.count, 1)
        XCTAssertEqual(group.diffPixels, 128)
        XCTAssertEqual(group.afterRect, RectValue(x: 0, y: 0, width: 16, height: 8))
        XCTAssertEqual(try DiffEngine().rawChangedPixelRatio(before: before, after: after, options: options), 1)
    }

    /// 透過画素は白背景に合成してから比べる（docs/spec/08 Step 1 / Step 3）。
    /// 透過 PNG と白背景のスクショは見た目が同じなので、変更候補にも変更画素にもならない。
    func testTransparentPixelsCompareAsCompositedOntoWhite() async throws {
        let transparent = try makeTransparentImage()
        let white = try makeImage(gray: 1)

        let groups = try await DiffEngine().detectDiffs(before: transparent, after: white)

        XCTAssertTrue(groups.isEmpty, "transparent vs white must not be a change: \(groups)")
        XCTAssertEqual(try DiffEngine().rawChangedPixelRatio(before: transparent, after: white), 0)
        // 合成後も、透過（= 白）と黒の違いは変更として残る。
        XCTAssertEqual(try DiffEngine().rawChangedPixelRatio(before: transparent, after: try makeImage(gray: 0)), 1)
    }

    private func makeTransparentImage() throws -> CGImage {
        let context = try XCTUnwrap(CGContext(data: nil, width: 16, height: 8, bitsPerComponent: 8,
                                              bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                              bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.clear(CGRect(x: 0, y: 0, width: 16, height: 8))
        return try XCTUnwrap(context.makeImage())
    }

    private func makeImage(gray: CGFloat) throws -> CGImage {
        let context = try XCTUnwrap(CGContext(data: nil, width: 16, height: 8, bitsPerComponent: 8,
                                              bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                              bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.setFillColor(CGColor(gray: gray, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: 16, height: 8))
        return try XCTUnwrap(context.makeImage())
    }
}
