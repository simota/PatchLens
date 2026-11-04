import XCTest
import CoreGraphics
@testable import PatchLens

/// DiffEngine の高速化（画素ごとの sqrt を整数境界との比較へ置き換え、raw 比率と候補抽出を
/// 1 回の解析で返す）が、旧実装と同じ判定・同じ結果を返すことを固定する回帰テスト。
final class DiffEngineEquivalenceTests: XCTestCase {
    /// 整数境界 k について「D >= k ⇔ sqrt(Double(D)) > threshold」が D の全域（0...255²×3）で成り立つ。
    func testColorDistanceBoundaryMatchesSqrtPredicateForEveryDistance() {
        let thresholds: [Double] = [
            0, 0.5, 1, 1.0000000000000002, 23.999999999999996, 24, 24.000000000000004, 24.5,
            100, 254.99, 255, 441.67295593006367, 441.673, 442, 1e9, Double.greatestFiniteMagnitude
        ]
        for threshold in thresholds {
            let boundary = DiffEngine.minimumExceedingColorDistanceSquared(threshold)
            for distanceSquared in 0...(255 * 255 * 3) {
                let expected = sqrt(Double(distanceSquared)) > threshold
                if (distanceSquared >= boundary) != expected {
                    XCTFail("threshold \(threshold): D=\(distanceSquared) boundary=\(boundary)")
                    break
                }
            }
        }
    }

    /// 整数境界 k について「|Δa| >= k ⇔ Double(|Δa|) / 255 > threshold」が 0...255 で成り立つ。
    func testAlphaBoundaryMatchesDivisionPredicateForEveryDelta() {
        let thresholds: [Double] = [0, 0.001, 0.05, 1.0 / 255.0, 2.0 / 255.0, 0.5, 0.999, 1]
        for threshold in thresholds {
            let boundary = DiffEngine.minimumExceedingAlphaDelta(threshold)
            for delta in 0...255 {
                XCTAssertEqual(delta >= boundary, Double(delta) / 255.0 > threshold,
                               "threshold \(threshold): delta=\(delta) boundary=\(boundary)")
            }
        }
    }

    /// 1 回の解析で返す groups / raw は、detectDiffs と rawChangedPixelRatio を個別に呼んだ結果と同一。
    func testCombinedAnalysisMatchesSeparateCalls() async throws {
        var generator = SplitMix64(seed: 0x5EED)
        let optionVariants: [DiffOptions] = {
            var fine = DiffOptions.default
            fine.cellSize = 4
            fine.colorThreshold = 10.5
            var merged = DiffOptions.default
            merged.mergeDistance = 12
            merged.minimumDensity = 0
            return [.default, fine, merged]
        }()

        for _ in 0..<4 {
            let (before, after) = try makeNoisyPair(width: 97, height: 61, generator: &generator)
            for options in optionVariants {
                let engine = DiffEngine()
                let separateGroups = try await engine.detectDiffs(before: before, after: after, options: options)
                let separateRaw = try engine.rawChangedPixelRatio(before: before, after: after, options: options)
                let combined = try engine.detectDiffsWithRawRatio(before: before, after: after, options: options)

                XCTAssertEqual(combined.groups, separateGroups)
                XCTAssertEqual(combined.rawRatio, separateRaw)
                XCTAssertGreaterThan(separateRaw, 0)
            }
        }
    }

    /// 不正入力は個別 API と同じく `diffFailed` で失敗する。
    func testCombinedAnalysisRejectsMismatchedSizes() throws {
        var generator = SplitMix64(seed: 1)
        let (small, _) = try makeNoisyPair(width: 8, height: 8, generator: &generator)
        let (large, _) = try makeNoisyPair(width: 9, height: 8, generator: &generator)
        XCTAssertThrowsError(try DiffEngine().detectDiffsWithRawRatio(before: small, after: large)) { error in
            guard case PatchLensError.diffFailed = error else {
                return XCTFail("unexpected error: \(error)")
            }
        }
    }

    // MARK: - Helpers

    /// 背景はノイズ、中央付近に solid ブロックを加えた after を作る（候補・raw ともに非ゼロになる）。
    private func makeNoisyPair(
        width: Int,
        height: Int,
        generator: inout SplitMix64
    ) throws -> (CGImage, CGImage) {
        var before = [UInt8](repeating: 255, count: width * height * 4)
        for index in stride(from: 0, to: before.count, by: 4) {
            before[index] = UInt8(truncatingIfNeeded: generator.next())
            before[index + 1] = UInt8(truncatingIfNeeded: generator.next())
            before[index + 2] = UInt8(truncatingIfNeeded: generator.next())
        }
        var after = before
        for index in stride(from: 0, to: after.count, by: 4) where generator.next() % 5 == 0 {
            after[index] &+= UInt8(truncatingIfNeeded: generator.next() % 64)
        }
        for y in (height / 4)..<(height / 2) {
            for x in (width / 4)..<(width / 2) {
                let index = (y * width + x) * 4
                after[index] = 0
                after[index + 1] = 0
                after[index + 2] = 0
            }
        }
        return (try makeImage(before, width: width, height: height),
                try makeImage(after, width: width, height: height))
    }

    private func makeImage(_ bytes: [UInt8], width: Int, height: Int) throws -> CGImage {
        let provider = try XCTUnwrap(CGDataProvider(data: Data(bytes) as CFData))
        return try XCTUnwrap(CGImage(
            width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32,
            bytesPerRow: width * 4,
            space: CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
            provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent
        ))
    }
}

/// 決定的な擬似乱数（テスト入力を毎回同じにする）。
private struct SplitMix64 {
    var state: UInt64
    init(seed: UInt64) { state = seed }
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE5_E9B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}
