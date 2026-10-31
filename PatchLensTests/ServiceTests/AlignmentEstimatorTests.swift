import XCTest
import CoreGraphics
@testable import PatchLens

/// AlignmentEstimator のスパイク検証。
/// 既知オフセットの合成ペアで recovered offset が許容内・高 confidence、
/// ノイズ/無関係ペアで低 confidence（Unclear-bias guardrail が発火する）ことを示す。
final class AlignmentEstimatorTests: XCTestCase {

    // MARK: - Image builders (OOM-safe single pass)

    /// `paint(x, y)` が返すグレー値（0...255）を 1 パスで書き込んだ画像を生成する。
    /// 散点 compose 連鎖はフル再描画が積み重なりクラッシュするため単一バッファに直接書く。
    private func makeGray(width: Int, height: Int, paint: (Int, Int) -> UInt8) -> CGImage {
        let bpp = 4, bytesPerRow = width * bpp
        var buf = [UInt8](repeating: 0, count: height * bytesPerRow)
        for y in 0..<height {
            for x in 0..<width {
                let i = y * bytesPerRow + x * bpp
                let v = paint(x, y)
                buf[i] = v; buf[i + 1] = v; buf[i + 2] = v; buf[i + 3] = 255
            }
        }
        let cs = CGColorSpace(name: CGColorSpace.sRGB)!
        return buf.withUnsafeMutableBytes { ptr -> CGImage in
            CGContext(data: ptr.baseAddress, width: width, height: height, bitsPerComponent: 8,
                      bytesPerRow: bytesPerRow, space: cs,
                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!.makeImage()!
        }
    }

    /// グレー値 v を「黒 + α = 255 − v」の半透明画素で表した画像。白背景に合成すると v に戻り、
    /// `makeGray` と同じ見た目になる（透過 PNG と白背景スクショの組を模す）。
    private func makeTranslucentBlack(width: Int, height: Int, paint: (Int, Int) -> UInt8) -> CGImage {
        let bpp = 4, bytesPerRow = width * bpp
        var buf = [UInt8](repeating: 0, count: height * bytesPerRow)
        for y in 0..<height {
            for x in 0..<width {
                // premultipliedLast なので RGB は 0 のまま α だけを書く。
                buf[y * bytesPerRow + x * bpp + 3] = 255 - paint(x, y)
            }
        }
        let cs = CGColorSpace(name: CGColorSpace.sRGB)!
        return buf.withUnsafeMutableBytes { ptr -> CGImage in
            CGContext(data: ptr.baseAddress, width: width, height: height, bitsPerComponent: 8,
                      bytesPerRow: bytesPerRow, space: cs,
                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!.makeImage()!
        }
    }

    /// 構造のある決定的・非周期テクスチャ（相関が単一ピークでロックできる）。
    /// 短周期ストライプはエイリアシングで偽ピークを生む（実 UI スクショには無い性質）ため避け、
    /// 低周波の勾配 + 一意位置の高コントラストブロックで唯一の鋭いピークを作る。
    private func texture(_ x: Int, _ y: Int) -> UInt8 {
        // 低周波の連続勾配（画像内で単調変化、周期エイリアスを起こさない）。
        let gradient = Double(x) * 0.25 + Double(y) * 0.2
        // 一意な絶対位置に置いた高コントラスト矩形（ランドマーク）で分散を確保する。
        let blocks: [(Int, Int, Int, Int)] = [
            (40, 30, 60, 50), (180, 70, 40, 70), (90, 150, 80, 40),
            (220, 180, 50, 50), (30, 200, 40, 30), (250, 30, 30, 90)
        ]
        for (bx, by, bw, bh) in blocks where x >= bx && x < bx + bw && y >= by && y < by + bh {
            // 各ブロックを異なる強度にして相関の手掛かりを増やす。
            return UInt8((180 + bx + by) % 256)
        }
        return UInt8(max(0, min(255, Int(gradient) + 10)))
    }

    /// 決定的疑似乱数ノイズ（無相関ペア生成用）。
    private func noise(_ x: Int, _ y: Int, seed: Int) -> UInt8 {
        var h = UInt32(truncatingIfNeeded: (x &* 73856093) ^ (y &* 19349663) ^ (seed &* 83492791))
        h ^= h >> 13; h = h &* 0x5bd1e995; h ^= h >> 15
        return UInt8(h & 0xFF)
    }

    // MARK: - Known-offset recovery

    func testRecoversKnownOffsetWithHighConfidence() throws {
        let w = 320, h = 240
        // verify は baseline を (shiftDX, shiftDY) だけ平行移動した像とする。
        // verify[x,y] = baseline[x - shiftDX, y - shiftDY]。
        let shiftDX = 12, shiftDY = -8
        let baseline = makeGray(width: w, height: h) { x, y in texture(x, y) }
        let verify = makeGray(width: w, height: h) { x, y in
            texture(x - shiftDX, y - shiftDY)
        }

        let result = try AlignmentEstimator().estimate(baseline: baseline, verify: verify)

        // 契約: offset は verify を baseline に重ねるための平行移動。
        // verify が +shift ずれているなら、登録に必要な offset は -shift。
        // 作業解像度 96/長辺 → ダウンスケール ~0.3。逆写像後の許容は数 px。
        let tolerance: CGFloat = 6
        XCTAssertEqual(result.offset.x, CGFloat(-shiftDX), accuracy: tolerance,
                       "recovered dx must register verify back onto baseline (= -shift)")
        XCTAssertEqual(result.offset.y, CGFloat(-shiftDY), accuracy: tolerance,
                       "recovered dy must register verify back onto baseline (= -shift)")
        XCTAssertGreaterThanOrEqual(result.confidence, AlignmentEstimator.minimumConfidence,
                                    "clean structured match must be confident")
        XCTAssertTrue(AlignmentEstimator.isConfident(result))
    }

    func testRecoversZeroOffsetForIdenticalImages() throws {
        let w = 300, h = 300
        let img = makeGray(width: w, height: h) { x, y in texture(x, y) }
        let result = try AlignmentEstimator().estimate(baseline: img, verify: img)

        XCTAssertEqual(result.offset.x, 0, accuracy: 4)
        XCTAssertEqual(result.offset.y, 0, accuracy: 4)
        XCTAssertEqual(result.scale, 1.0, accuracy: 0.0001, "identical images need no rescale")
        XCTAssertGreaterThanOrEqual(result.confidence, AlignmentEstimator.minimumConfidence)
    }

    /// 透過画素は白背景に合成してから相関を取る（docs/spec/08）。黒に合成すると半透明の像は
    /// 全面が黒に潰れ、白背景の baseline との正しい位置合わせが低 confidence で捨てられる。
    func testRecoversOffsetWhenVerifyIsTranslucentOverWhite() throws {
        let w = 320, h = 240
        let shiftDX = 12, shiftDY = -8
        let baseline = makeGray(width: w, height: h) { x, y in texture(x, y) }
        let verify = makeTranslucentBlack(width: w, height: h) { x, y in
            texture(x - shiftDX, y - shiftDY)
        }

        let result = try AlignmentEstimator().estimate(baseline: baseline, verify: verify)

        XCTAssertTrue(AlignmentEstimator.isConfident(result),
                      "translucent verify composited onto white must match the opaque baseline")
        XCTAssertEqual(result.offset.x, CGFloat(-shiftDX), accuracy: 6)
        XCTAssertEqual(result.offset.y, CGFloat(-shiftDY), accuracy: 6)
    }

    // MARK: - Sub-cell offsets at screenshot resolution

    /// 作業解像度（長辺 96px）では 1 セルが 15px に当たる 1440×900 でも、セル未満のずれを
    /// 実ピクセル精度で復元する。粗い解のままだと 7px のずれが 0 か 15px に丸められ、
    /// 採点領域がずれて未変更の doNotChange まで `violated` になる。
    func testRecoversSubCellOffsetOnScreenshotSizedImages() throws {
        let w = 1440, h = 900
        let shiftDX = 7, shiftDY = -5
        let baseline = makeGray(width: w, height: h) { x, y in texture(x / 4, y / 4) }
        let verify = makeGray(width: w, height: h) { x, y in
            texture((x - shiftDX) / 4, (y - shiftDY) / 4)
        }

        let result = try AlignmentEstimator().estimate(baseline: baseline, verify: verify)

        XCTAssertTrue(AlignmentEstimator.isConfident(result))
        XCTAssertEqual(result.scale, 1.0, accuracy: 0.0001)
        XCTAssertEqual(result.offset.x, CGFloat(-shiftDX), accuracy: 1,
                       "offset must not be quantized to the 15px working cell")
        XCTAssertEqual(result.offset.y, CGFloat(-shiftDY), accuracy: 1,
                       "offset must not be quantized to the 15px working cell")
    }

    /// 同一の大きな画像では精密化後も厳密に 0 を返す（既存の等寸採点を変えない）。
    func testIdenticalScreenshotSizedImagesKeepZeroOffset() throws {
        let image = makeGray(width: 1440, height: 900) { x, y in texture(x / 4, y / 4) }

        let result = try AlignmentEstimator().estimate(baseline: image, verify: image)

        XCTAssertEqual(result.offset.x, 0)
        XCTAssertEqual(result.offset.y, 0)
        XCTAssertEqual(result.scale, 1.0, accuracy: 0.0001)
        XCTAssertTrue(AlignmentEstimator.isConfident(result))
    }

    // MARK: - Anisotropic pairs

    /// 高さだけ違う（ビューポートが短い）verify は等方な m で表せない。平均の m で採点すると
    /// 画像端で十数 px ずれ、未変更領域を偽 `violated`、触れていない change を偽 `satisfied` にする。
    /// 旧実装は異方差 2% で confidence を 1 割しか減らさず、採点に流していた。
    func testDifferentAspectPairIsNotConfident() throws {
        let baseline = makeGray(width: 1440, height: 900) { x, y in texture(x / 4, y / 4) }
        let verify = makeGray(width: 1440, height: 880) { x, y in texture(x / 4, y / 4) }

        let result = try AlignmentEstimator().estimate(baseline: baseline, verify: verify)

        XCTAssertFalse(AlignmentEstimator.isConfident(result),
                       "an isotropic scale cannot register a pair whose axes need different densities")
    }

    /// 縮小時の寸法の丸め（641×481 → 321×241）は 1px 未満の異方差なので棄却しない。
    func testRoundedDownscaleStaysConfident() throws {
        let baseline = makeGray(width: 641, height: 481) { x, y in texture(x / 2, y / 2) }
        let verify = makeGray(width: 321, height: 241) { x, y in texture(x, y) }

        let result = try AlignmentEstimator().estimate(baseline: baseline, verify: verify)

        XCTAssertTrue(AlignmentEstimator.isConfident(result))
        XCTAssertEqual(result.scale, 0.5, accuracy: 0.01)
    }

    // MARK: - Low confidence on garbage

    func testNoisePairYieldsLowConfidence() throws {
        let w = 256, h = 256
        let baseline = makeGray(width: w, height: h) { x, y in self.noise(x, y, seed: 1) }
        let verify = makeGray(width: w, height: h) { x, y in self.noise(x, y, seed: 9999) }

        let result = try AlignmentEstimator().estimate(baseline: baseline, verify: verify)

        XCTAssertLessThan(result.confidence, AlignmentEstimator.minimumConfidence,
                          "uncorrelated noise must produce low confidence (Unclear-bias guardrail fires)")
        XCTAssertFalse(AlignmentEstimator.isConfident(result),
                       "low-confidence result must report not-confident so callers force .unclear")
    }

    /// 高/低 confidence の明瞭な分離（スパイクゲートの定量根拠）。
    func testCleanSeparationBetweenMatchAndNoise() throws {
        let w = 256, h = 256
        let baseline = makeGray(width: w, height: h) { x, y in texture(x, y) }
        let matched = makeGray(width: w, height: h) { x, y in texture(x - 10, y - 5) }
        let garbage = makeGray(width: w, height: h) { x, y in self.noise(x, y, seed: 7) }

        let estimator = AlignmentEstimator()
        let good = try estimator.estimate(baseline: baseline, verify: matched)
        let bad = try estimator.estimate(baseline: baseline, verify: garbage)

        XCTAssertGreaterThan(good.confidence - bad.confidence, 0.2,
                             "confidence separation between true match and noise must be clear")
    }
}
