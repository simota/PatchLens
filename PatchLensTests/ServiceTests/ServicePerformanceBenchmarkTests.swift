import XCTest
import CoreGraphics
@testable import PatchLens

/// 画素処理サービス（Alignment / Diff / Conformance）の所要時間を記録するベンチマーク。
///
/// 性能のしきい値は検査しない（CI ランナーの揺らぎで偽の失敗を出さないため）。
/// 各ケースを複数回計測し、`PATCHLENS_BENCH <name> median=<ms> min=<ms> max=<ms>` をログへ出す。
/// 最適化の前後で同じテストを同じ構成（`make test` = Debug）で走らせ、ログを比較する。
/// 結果の正しさは各サービスの機能テストが担保し、ここでは出力が空でないことだけを確かめる。
final class ServicePerformanceBenchmarkTests: XCTestCase {
    private let width = 720
    private let height = 450

    func testBenchmarkAlignmentEstimate() throws {
        let baseline = makeScene(width: width, height: height, shift: 0, changed: false)
        let verify = makeScene(width: width, height: height, shift: 3, changed: true)
        var result: AlignmentResult?
        try record("alignment.estimate", iterations: 3) {
            result = try AlignmentEstimator().estimate(baseline: baseline, verify: verify)
        }
        XCTAssertNotNil(result)
    }

    func testBenchmarkDiffDetectAndRawRatio() async throws {
        let before = makeScene(width: width, height: height, shift: 0, changed: false)
        let after = makeScene(width: width, height: height, shift: 0, changed: true)
        var groupCount = 0
        try await recordAsync("diff.detectDiffs+rawRatio", iterations: 5) {
            let engine = DiffEngine()
            groupCount = try await engine.detectDiffs(before: before, after: after).count
            _ = try engine.rawChangedPixelRatio(before: before, after: after)
        }
        XCTAssertGreaterThan(groupCount, 0)
    }

    func testBenchmarkConformanceGrade() async throws {
        let baseline = makeScene(width: width, height: height, shift: 0, changed: false)
        let verify = makeScene(width: width, height: height, shift: 0, changed: true)
        // 型推論の探索が爆発しないよう、クロージャの型と各部分式を明示する
        // （Xcode 16.4 で "unable to type-check this expression in reasonable time" になった）。
        let annotations: [Annotation] = (0..<8).map { (index: Int) -> Annotation in
            let isChange: Bool = index.isMultiple(of: 2)
            let type: AnnotationType = isChange ? AnnotationType.layout : AnnotationType.constraint
            let x: CGFloat = CGFloat(20 + index * 80)
            let y: CGFloat = CGFloat(40 + (index % 3) * 120)
            let rect = RectValue(x: x, y: y, width: 160, height: 110)
            return Annotation(
                id: "A\(index + 1)", type: type, mode: .single,
                targetRect: rect,
                beforeRect: nil, afterRect: nil, callout: nil, instruction: "",
                before: nil, after: nil, priority: .medium, classification: nil,
                doNotChange: !isChange, tags: [], status: .confirmed
            )
        }
        let alignments = [
            AlignmentResult(offset: PointValue(x: 0, y: 0), scale: 1.0, confidence: 0.95),
            AlignmentResult(offset: PointValue(x: 0.5, y: -0.5), scale: 1.25, confidence: 0.95)
        ]
        for alignment in alignments {
            var verdictCount = 0
            try await recordAsync("conformance.grade.scale\(alignment.scale)", iterations: 5) {
                verdictCount = try await ConformanceEngine().grade(
                    annotations: annotations, baseline: baseline, verify: verify, alignment: alignment
                ).count
            }
            XCTAssertGreaterThan(verdictCount, 0)
        }
    }

    // MARK: - Measurement

    private func record(_ name: String, iterations: Int, _ body: () throws -> Void) rethrows {
        var samples: [Double] = []
        for _ in 0..<iterations {
            let start = DispatchTime.now().uptimeNanoseconds
            try body()
            samples.append(Double(DispatchTime.now().uptimeNanoseconds - start) / 1_000_000)
        }
        report(name, samples)
    }

    private func recordAsync(_ name: String, iterations: Int, _ body: () async throws -> Void) async rethrows {
        var samples: [Double] = []
        for _ in 0..<iterations {
            let start = DispatchTime.now().uptimeNanoseconds
            try await body()
            samples.append(Double(DispatchTime.now().uptimeNanoseconds - start) / 1_000_000)
        }
        report(name, samples)
    }

    private func report(_ name: String, _ samples: [Double]) {
        let sorted = samples.sorted()
        let median = sorted[sorted.count / 2]
        let line = String(format: "PATCHLENS_BENCH %@ median=%.1fms min=%.1fms max=%.1fms n=%d",
                          name, median, sorted.first ?? 0, sorted.last ?? 0, sorted.count)
        print(line)
    }

    // MARK: - Synthetic scene

    /// 合成 UI 風画像: 縦グラデーション背景 + 格子状のカード。`changed` で一部カードの色を変え、
    /// `shift` で全体を右下へずらす（位置合わせの探索が意味のある相関面を持つように）。
    private func makeScene(width: Int, height: Int, shift: Int, changed: Bool) -> CGImage {
        let bytesPerRow = width * 4
        var buffer = [UInt8](repeating: 0, count: height * bytesPerRow)
        for y in 0..<height {
            for x in 0..<width {
                let sx = x - shift, sy = y - shift
                var color = (UInt8(clamping: 200 + sy / 20), UInt8(clamping: 210 + sy / 30), UInt8(240))
                let cardColumn = sx / 90, cardRow = sy / 75
                let inCard = sx >= 0 && sy >= 0 && sx % 90 >= 10 && sy % 75 >= 12
                if inCard {
                    color = (UInt8(truncatingIfNeeded: 40 + cardColumn * 23),
                             UInt8(truncatingIfNeeded: 60 + cardRow * 31), 120)
                    if changed && (cardColumn + cardRow).isMultiple(of: 3) {
                        color = (230, 70, 50)
                    }
                }
                let index = y * bytesPerRow + x * 4
                buffer[index] = color.0
                buffer[index + 1] = color.1
                buffer[index + 2] = color.2
                buffer[index + 3] = 255
            }
        }
        let colorSpace = CGColorSpace(name: CGColorSpace.sRGB)!
        return buffer.withUnsafeMutableBytes { pointer -> CGImage in
            CGContext(data: pointer.baseAddress, width: width, height: height, bitsPerComponent: 8,
                      bytesPerRow: bytesPerRow, space: colorSpace,
                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!.makeImage()!
        }
    }
}
