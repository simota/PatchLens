import Foundation
import CoreGraphics

/// verify 画像を baseline 画像へ登録（registration）した結果。
/// すべて Image Coordinate（原点=画像左上、単位=実ピクセル）。
struct AlignmentResult: Equatable {
    /// verify を baseline に重ねる（登録する）ための平行移動（px）。dx>0=右, dy>0=下。
    /// 規約: baseline(x,y) は verify(x - offset.x, y - offset.y) に対応する。
    /// したがって verify が baseline から +s ずれているとき offset は -s になる。
    /// `ImageAsset.alignmentOffset` にそのまま供給できる形。
    var offset: PointValue
    /// baseline→verify の**画素密度比 m**（1.0=同倍率、2.0=verify が 2× 密 ≒ Retina）。
    /// 規約: baseline(x,y) ↔ verify(m·(x − offset.x), m·(y − offset.y))。
    /// ConformanceEngine の scale-aware resample（verifyOrigin = m·(bMin − off), cellWidth = m）
    /// はこの密度比を直接消費する。NCC 探索の内部スケール候補 s とは別物であることに注意
    /// （s はフレーム正規化後の伸縮率で、m = verify実寸 / (baseline実寸 · s)）。
    var scale: Double
    /// 登録の信頼度（0...1）。相関ピークの鋭さで較正される。
    var confidence: Double
}

/// baseline / verify ペアから offset・scale を推定する。
///
/// 方針: 依存なしで決定的・単体テスト可能な粗い正規化相互相関（NCC）。
/// 1. 両画像を固定の作業解像度のグレースケールへダウンサンプル。
/// 2. スケール候補 × 整数オフセット格子を全探索し、重なり画素の NCC を最大化する解を選ぶ。
/// 3. confidence = ピーク NCC を、最良ピークと次点ピークのマージンで鋭くした値。
///    ノイズ/無関係ペアは相関面が平坦になりピークが立たないため低 confidence になる。
/// 4. confident な登録だけ、解像度を 2 倍ずつ上げてオフセットを詰め、実ピクセルへ逆写像する。
///    作業解像度のセルは長辺 1440px で 15px 相当あり、その丸め誤差がそのまま採点領域のずれになるため。
struct AlignmentEstimator {

    // MARK: - Threshold contract

    /// confidence の下限。これを下回る登録は信頼できない。
    /// 呼び出し側の契約（後段フェーズの verdict 列挙はここでは未定義だが意味だけ確定する）:
    /// `confidence < minimumConfidence` のとき、対象領域の verdict は必ず `.unclear` に倒し、
    /// 決して `.violated`（違反確定）にしてはならない（Unclear-bias guardrail）。
    /// これにより不確実な登録が偽陽性の「違反」判定を生むことを防ぐ。
    static let minimumConfidence: Double = 0.55

    /// `confidence >= minimumConfidence` か。呼び出し側はこれが false の領域を `.unclear` に倒す。
    static func isConfident(_ result: AlignmentResult) -> Bool {
        result.confidence >= minimumConfidence
    }

    /// 軸別の密度比 mX / mY を等方な m で代表させたときに許す、画像端での誤登録の上限（verify px）。
    /// これを超える登録は confidence 0 にして全領域を `.unclear` に倒す。
    static let maximumAnisotropicMisregistration: Double = 1

    // MARK: - Tunables

    /// グレースケール作業バッファの長辺（px）。小さいほど高速・粗い。
    private let workingMaxDimension: Int
    /// 探索する平行移動の最大量（作業解像度のセル単位、上下左右）。
    private let searchRadius: Int
    /// 探索するスケール候補（verify に掛ける倍率）。
    private let scaleCandidates: [Double]
    /// オフセット精密化の最終解像度の長辺（px）。baseline がこれ以下なら実寸まで詰める。
    /// 超える場合の残差は `長辺 / refinementMaxDimension / 2` px 以内（4K の 3840px で 1px 未満、
    /// 5K で約 1.25px）。最終段の計算量（約 25 × 2048×1152 画素）と作業バッファ（各約 19MB）を
    /// 粗探索と同程度に抑えるための上限で、Retina / 4K の全画素を毎回走査しない。
    private let refinementMaxDimension: Int
    /// 精密化の各段で、前段の解の周囲を探索するセル数（上下左右）。
    /// 前段の丸め（±0.5 セル）は 2 倍解像度で ±1 セルになるため、補間の揺れを含めて 2 とする。
    private static let refinementRadius = 2

    init(
        workingMaxDimension: Int = 96,
        searchRadius: Int = 24,
        scaleCandidates: [Double] = [0.9, 0.95, 1.0, 1.05, 1.1],
        refinementMaxDimension: Int = 2048
    ) {
        self.workingMaxDimension = max(8, workingMaxDimension)
        self.searchRadius = max(1, searchRadius)
        self.scaleCandidates = scaleCandidates.isEmpty ? [1.0] : scaleCandidates
        self.refinementMaxDimension = max(self.workingMaxDimension, refinementMaxDimension)
    }

    // MARK: - API

    /// baseline に verify を登録する。失敗時は throw せず低 confidence 結果を返す方針だが、
    /// 画素取得不能（CGContext 生成失敗）は内部不変条件違反なので throw する。
    func estimate(baseline: CGImage, verify: CGImage) throws -> AlignmentResult {
        // baseline を作業解像度へ。verify も同じ作業解像度の「実寸比」で扱うため、
        // baseline 基準の縮小率 `downscale` を共有し、verify は scale 候補ごとに再サンプルする。
        let downscale = workingDownscale(for: baseline)
        let baseW = max(1, Int((Double(baseline.width) * downscale).rounded()))
        let baseH = max(1, Int((Double(baseline.height) * downscale).rounded()))
        let baseGray = try grayscale(from: baseline, width: baseW, height: baseH)

        var best: (ncc: Double, offset: (Int, Int), scale: Double)?
        var minNCC: Double = 1.0

        for scale in scaleCandidates {
            // verify を「baseline 作業解像度 × scale」でサンプルする。
            let vW = max(1, Int((Double(baseW) * scale).rounded()))
            let vH = max(1, Int((Double(baseH) * scale).rounded()))
            let verifyGray = try grayscale(from: verify, width: vW, height: vH)

            for dy in -searchRadius...searchRadius {
                for dx in -searchRadius...searchRadius {
                    guard let ncc = normalizedCrossCorrelation(
                        base: baseGray, baseW: baseW, baseH: baseH,
                        moving: verifyGray, movingW: vW, movingH: vH,
                        offsetX: dx, offsetY: dy
                    ) else { continue }

                    minNCC = min(minNCC, ncc)
                    if best == nil || ncc > best!.ncc {
                        best = (ncc, (dx, dy), scale)
                    }
                }
            }
        }

        guard let winner = best else {
            return AlignmentResult(offset: PointValue(x: 0, y: 0), scale: 1.0, confidence: 0)
        }

        // 候補 s（フレーム正規化後の伸縮率）を実画素の密度比 m に変換する。
        // verify は「baseline 作業解像度 × s」のバッファへ**全体を**描かれるため、
        // working 1px が表す verify 実画素は verify実寸/(baseline実寸·s)。これが m。
        // 例: baseline 1×(W) / verify 2×(2W) の同一シーンは s=1.0 がピークになり m=2.0
        // （Retina 差はここで初めて顕在化する。s をそのまま返すと密度差が常に 1.0 に見え、
        //  ConformanceEngine が 2× 画像を等寸比較して偽 .violated を出す）。
        let mX = Double(verify.width) / (Double(baseline.width) * winner.scale)
        let mY = Double(verify.height) / (Double(baseline.height) * winner.scale)

        var confidence = calibrateConfidence(peak: winner.ncc, floor: minNCC)
        // 軸別密度が食い違う（アスペクト比の異なるペアを押し込んだ）登録は等方 m では表現
        // できず、平均の m で採点すると画像端で |mX − mY| / 2 × 長辺 だけ誤登録になる
        // （1440×900 と 1440×855 なら x 端で約 36px）。そのずれは未変更の doNotChange を偽
        // `violated` に、触れていない change を偽 `satisfied` にするため、減衰ではなく棄却する。
        // 許容は手動オフセット fallback と同じ 1px（解像度の丸め誤差は通す）。
        let misregistration = abs(mX - mY) / 2 * Double(max(baseline.width, baseline.height))
        if misregistration > Self.maximumAnisotropicMisregistration {
            confidence = 0
        }

        // 作業解像度のオフセット → baseline 実ピクセルへ逆写像。
        // （規約 baseline(x) ↔ verify(m·(x − offset)) における offset はこの値で整合する。）
        // 採点に使われる confident な登録だけ精密化する。低 confidence は全領域 unclear になり
        // offset を使わないため、粗い解のまま返して計算を省く。
        var realDX = Double(winner.offset.0) / downscale
        var realDY = Double(winner.offset.1) / downscale
        if confidence >= Self.minimumConfidence {
            (realDX, realDY) = try refineOffset(
                baseline: baseline, verify: verify, scale: winner.scale,
                coarseDownscale: downscale, coarseOffset: winner.offset
            )
        }

        return AlignmentResult(
            offset: PointValue(x: CGFloat(realDX), y: CGFloat(realDY)),
            scale: (mX + mY) / 2,
            confidence: confidence
        )
    }

    // MARK: - Offset refinement

    /// 粗探索のオフセットを、解像度を 2 倍ずつ上げながら前段の解の近傍だけ再探索して詰める
    /// （coarse-to-fine）。スケール候補 s と confidence は粗探索の結果を維持する。
    /// 返り値は baseline 実ピクセル単位の offset。
    private func refineOffset(
        baseline: CGImage,
        verify: CGImage,
        scale: Double,
        coarseDownscale: Double,
        coarseOffset: (Int, Int)
    ) throws -> (Double, Double) {
        let longSide = max(baseline.width, baseline.height)
        let finalDownscale = min(1.0, Double(refinementMaxDimension) / Double(longSide))
        var downscale = coarseDownscale
        var offset = coarseOffset

        while downscale < finalDownscale {
            let next = min(finalDownscale, downscale * 2)
            let ratio = next / downscale
            let baseW = max(1, Int((Double(baseline.width) * next).rounded()))
            let baseH = max(1, Int((Double(baseline.height) * next).rounded()))
            let vW = max(1, Int((Double(baseW) * scale).rounded()))
            let vH = max(1, Int((Double(baseH) * scale).rounded()))
            let baseGray = try grayscale(from: baseline, width: baseW, height: baseH)
            let verifyGray = try grayscale(from: verify, width: vW, height: vH)

            let centerX = Int((Double(offset.0) * ratio).rounded())
            let centerY = Int((Double(offset.1) * ratio).rounded())
            // 同値のピークでは前段の解（中心）を優先し、探索順による偏りを持ち込まない。
            var best = (offset: (centerX, centerY), ncc: -Double.infinity)
            if let centerNCC = normalizedCrossCorrelation(
                base: baseGray, baseW: baseW, baseH: baseH,
                moving: verifyGray, movingW: vW, movingH: vH,
                offsetX: centerX, offsetY: centerY
            ) {
                best.ncc = centerNCC
            }
            let radius = Self.refinementRadius
            for dy in (centerY - radius)...(centerY + radius) {
                for dx in (centerX - radius)...(centerX + radius) {
                    // 中心は上で評価済み。
                    if dx == centerX && dy == centerY { continue }
                    guard let ncc = normalizedCrossCorrelation(
                        base: baseGray, baseW: baseW, baseH: baseH,
                        moving: verifyGray, movingW: vW, movingH: vH,
                        offsetX: dx, offsetY: dy
                    ) else { continue }
                    if ncc > best.ncc {
                        best = (offset: (dx, dy), ncc: ncc)
                    }
                }
            }
            offset = best.offset
            downscale = next
        }

        return (Double(offset.0) / downscale, Double(offset.1) / downscale)
    }

    // MARK: - Confidence calibration

    /// confidence = ピークの絶対高さ × 相関面のダイナミックレンジ。
    /// - 絶対高さ (height): NCC は -1...1。真の一致は ~0.9+、無相関は ~0。0..1 にクランプ。
    /// - レンジ (range = peak - floor): floor は探索全体の最小 NCC。
    ///   真の一致は明瞭なピークがあり floor との差が大きい。ノイズ/無関係ペアは
    ///   どのオフセットでも相関が低く平坦で、height も range も小さい。
    /// 隣接オフセット同士が高相関（滑らかなピーク近傍）でも誤って減点しないよう、
    /// 次点ではなく「面全体の最小値」を基準にしている点が要。
    private func calibrateConfidence(peak: Double, floor: Double) -> Double {
        let height = max(0, min(1, peak))
        let range = min(1, max(0, peak - floor))
        // height を主、range を補助係数にする。range 0.4 で飽和。
        let rangeFactor = min(1, range / 0.4)
        let raw = height * (0.6 + 0.4 * rangeFactor)
        return max(0, min(1, raw))
    }

    // MARK: - Correlation

    /// `moving` を (offsetX, offsetY) だけずらして `base` に重ね、重なり画素の NCC を返す。
    /// 重なりが小さすぎる場合は nil（不正な解として除外）。
    private func normalizedCrossCorrelation(
        base: [Double], baseW: Int, baseH: Int,
        moving: [Double], movingW: Int, movingH: Int,
        offsetX: Int, offsetY: Int
    ) -> Double? {
        // base 座標 (x, y) に対応する moving 座標は (x - offsetX, y - offsetY)。
        let xStart = max(0, offsetX)
        let yStart = max(0, offsetY)
        let xEnd = min(baseW, movingW + offsetX)
        let yEnd = min(baseH, movingH + offsetY)
        let overlapW = xEnd - xStart
        let overlapH = yEnd - yStart
        guard overlapW > 0, overlapH > 0 else { return nil }

        let count = overlapW * overlapH
        // 重なりが両画像の作業面積の 1/4 未満なら退ける（端だけ一致する偽ピーク防止）。
        let minOverlap = max(16, (baseW * baseH) / 4)
        guard count >= minOverlap else { return nil }

        // 探索全体で最も回数の多いループ。添字は上の重なり矩形で範囲内が保証されるため、
        // 配列の境界検査を外したバッファで読む（加算の順序・精度は変えない）。
        var sumA = 0.0, sumB = 0.0, sumAA = 0.0, sumBB = 0.0, sumAB = 0.0
        base.withUnsafeBufferPointer { base in
            moving.withUnsafeBufferPointer { moving in
                for y in yStart..<yEnd {
                    let baseRow = y * baseW
                    let movRow = (y - offsetY) * movingW - offsetX
                    for x in xStart..<xEnd {
                        let a = base[baseRow + x]
                        let b = moving[movRow + x]
                        sumA += a; sumB += b
                        sumAA += a * a; sumBB += b * b; sumAB += a * b
                    }
                }
            }
        }

        let n = Double(count)
        let meanA = sumA / n
        let meanB = sumB / n
        let covAB = sumAB / n - meanA * meanB
        let varA = sumAA / n - meanA * meanA
        let varB = sumBB / n - meanB * meanB
        let denom = (varA * varB).squareRoot()
        // 平坦画素（分散ほぼ 0）は相関を定義できない → 不一致扱いで 0。
        guard denom > 1e-6 else { return 0 }
        return covAB / denom
    }

    // MARK: - Image sampling

    private func workingDownscale(for image: CGImage) -> Double {
        let longSide = max(image.width, image.height)
        guard longSide > workingMaxDimension else { return 1.0 }
        return Double(workingMaxDimension) / Double(longSide)
    }

    /// CGImage を指定サイズのグレースケール（0...1, 行優先）へ。
    private func grayscale(from image: CGImage, width: Int, height: Int) throws -> [Double] {
        let bytesPerRow = width
        var pixels = [UInt8](repeating: 0, count: width * height)
        let colorSpace = CGColorSpaceCreateDeviceGray()
        // バッファポインタの有効期間内で context の生成〜描画を完結させる
        // （`&pixels` を init に渡すだけでは draw 時点でダングリングになり排他則違反）。
        try pixels.withUnsafeMutableBytes { buffer in
            guard let context = CGContext(
                data: buffer.baseAddress,
                width: width,
                height: height,
                bitsPerComponent: 8,
                bytesPerRow: bytesPerRow,
                space: colorSpace,
                bitmapInfo: CGImageAlphaInfo.none.rawValue
            ) else {
                throw PatchLensError.diffFailed
            }
            context.interpolationQuality = .medium
            // DiffEngine と同じく白背景に合成する（docs/spec/08）。0 初期化のままだと透過画素が
            // 黒になり、透過 PNG と白背景のスクショで輝度が反転して正しい位置合わせを捨ててしまう。
            let bounds = CGRect(x: 0, y: 0, width: width, height: height)
            context.setFillColor(gray: 1, alpha: 1)
            context.fill(bounds)
            context.draw(image, in: bounds)
        }
        return pixels.map { Double($0) / 255.0 }
    }
}
