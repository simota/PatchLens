import XCTest
import CoreGraphics
@testable import PatchLens

/// §1.5 scale-aware resampling の回帰 + 不変条件テスト。
///
/// 製品上の #1 不変条件: **エンジンは決して偽陽性の `.violated` を出さない** — これは
/// scale-aware resampling パス（Retina scale=2.0 を採点可能にする変更）でも破られてはならない。
///
/// S6（回帰）: scale=2.0 の faithful upscale が偽 `.violated` を生まないこと、歴史的バグ #1
///   （同一内容を scale 補正なしで等寸採点して doNotChange を偽 violated にする）が再発しないこと、
///   かつ真に変化した領域は resample 後も正しく `.satisfied` になること（カバレッジ証明）。
/// S7（不変条件）: confidence 不足・cap 超過の残余不確実性が `.unclear` に倒れること、
///   等寸（scale=1.0）パスが resampling 導入後も無回帰であること。
final class ConformanceScaleResamplingTests: XCTestCase {

    // MARK: - Image builders

    /// `paint(x, y)` が論理（baseline）座標の RGB を返す画像を、`scale` 倍の実ピクセル寸法で生成する。
    /// 各論理ピクセルを `scale`×`scale` ブロックへ複製する（exact nearest-neighbor upscale）。
    /// scale=1 なら baseline 寸法そのもの。scale=2 なら 2× の faithful upscale（Retina 相当）。
    private func makeImage(logicalWidth: Int, logicalHeight: Int, scale: Int,
                          colorSpaceName: CFString = CGColorSpace.sRGB,
                          paint: (Int, Int) -> (UInt8, UInt8, UInt8)) -> CGImage {
        let width = logicalWidth * scale, height = logicalHeight * scale
        let bpp = 4, bytesPerRow = width * bpp
        var buf = [UInt8](repeating: 0, count: height * bytesPerRow)
        for py in 0..<height {
            let ly = py / scale
            for px in 0..<width {
                let lx = px / scale
                let i = py * bytesPerRow + px * bpp
                let c = paint(lx, ly)
                buf[i] = c.0; buf[i + 1] = c.1; buf[i + 2] = c.2; buf[i + 3] = 255
            }
        }
        let cs = CGColorSpace(name: colorSpaceName)!
        return buf.withUnsafeMutableBytes { ptr -> CGImage in
            CGContext(data: ptr.baseAddress, width: width, height: height, bitsPerComponent: 8,
                      bytesPerRow: bytesPerRow, space: cs,
                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!.makeImage()!
        }
    }

    private let blue: (UInt8, UInt8, UInt8) = (51, 102, 204)
    private let red: (UInt8, UInt8, UInt8) = (255, 0, 0)
    private let white: (UInt8, UInt8, UInt8) = (245, 245, 245)
    private let black: (UInt8, UInt8, UInt8) = (16, 16, 16)

    private func inRect(_ x: Int, _ y: Int, _ r: (Int, Int, Int, Int)) -> Bool {
        x >= r.0 && x < r.0 + r.2 && y >= r.1 && y < r.1 + r.3
    }

    /// baseline 座標系で「構造のある」テクスチャ（白地 + 黒の格子帯）を描く paint。
    /// 一様色だと area-averaging が必ず一致してしまい resample 経路の検出力を弱める。
    /// 高周波な格子にすることで、resample が破綻すれば差分が出る = アンチトートロジー強化。
    private func texturePaint(_ x: Int, _ y: Int) -> (UInt8, UInt8, UInt8) {
        ((x / 4 + y / 4) % 2 == 0) ? white : black
    }

    /// fractional scale + fractional offset の faithful な verify 画像を生成する。
    /// 規約: `verify_coord = scale·(baseline_coord − offset)` ⇔ baseline_coord = verify_coord/scale + offset。
    /// よって verify ピクセル (vx,vy) は baseline 論理座標 (vx/scale + offset.x, vy/scale + offset.y) の
    /// コンテンツを表示する。`baselinePaint` を連続座標でサンプリング（floor）して焼き込む。
    /// `override(lx,ly)` が非 nil を返すと、その baseline 論理座標を真の変化として上書きできる。
    private func makeFaithfulVerify(
        baselineLogicalWidth bw: Int, baselineLogicalHeight bh: Int,
        scale: Double, offsetX: Double, offsetY: Double,
        baselinePaint: (Int, Int) -> (UInt8, UInt8, UInt8),
        override: ((Int, Int) -> (UInt8, UInt8, UInt8)?)? = nil
    ) -> CGImage {
        let width = Int((Double(bw) * scale).rounded())
        let height = Int((Double(bh) * scale).rounded())
        let bpp = 4, bytesPerRow = width * bpp
        var buf = [UInt8](repeating: 0, count: height * bytesPerRow)
        for py in 0..<height {
            let lyf = Double(py) / scale + offsetY
            let ly = Int(lyf.rounded(.down))
            for px in 0..<width {
                let lxf = Double(px) / scale + offsetX
                let lx = Int(lxf.rounded(.down))
                let clampedLx = min(max(lx, 0), bw - 1)
                let clampedLy = min(max(ly, 0), bh - 1)
                let c = override?(clampedLx, clampedLy) ?? baselinePaint(clampedLx, clampedLy)
                let i = py * bytesPerRow + px * bpp
                buf[i] = c.0; buf[i + 1] = c.1; buf[i + 2] = c.2; buf[i + 3] = 255
            }
        }
        let cs = CGColorSpace(name: CGColorSpace.sRGB)!
        return buf.withUnsafeMutableBytes { ptr -> CGImage in
            CGContext(data: ptr.baseAddress, width: width, height: height, bitsPerComponent: 8,
                      bytesPerRow: bytesPerRow, space: cs,
                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!.makeImage()!
        }
    }

    /// fractional offset を許す AlignmentResult。
    private func aligned(confidence: Double, scale: Double, offsetX: Double, offsetY: Double) -> AlignmentResult {
        AlignmentResult(offset: PointValue(x: CGFloat(offsetX), y: CGFloat(offsetY)),
                        scale: scale, confidence: confidence)
    }

    private func annotation(id: String, rect: (Int, Int, Int, Int), doNotChange: Bool) -> Annotation {
        Annotation(
            id: id, type: doNotChange ? .constraint : .layout, mode: .single,
            targetRect: RectValue(x: CGFloat(rect.0), y: CGFloat(rect.1),
                                  width: CGFloat(rect.2), height: CGFloat(rect.3)),
            beforeRect: nil, afterRect: nil, callout: nil, instruction: "",
            before: nil, after: nil, priority: .medium, classification: nil,
            doNotChange: doNotChange, tags: [], status: .confirmed
        )
    }

    private func aligned(confidence: Double, scale: Double) -> AlignmentResult {
        AlignmentResult(offset: PointValue(x: 0, y: 0), scale: scale, confidence: confidence)
    }

    // MARK: - DIAGNOSTIC — isolate content-misalignment vs resample-aliasing under scale

    func testSubPercentScaleDifference_DoesNotAccumulateFalseViolationsAtImageEdge() async throws {
        let paint: (Int, Int) -> (UInt8, UInt8, UInt8) = { x, _ in
            (x / 16) % 2 == 0 ? self.white : self.black
        }
        let baseline = makeImage(logicalWidth: 1600, logicalHeight: 400, scale: 1, paint: paint)
        let verify = makeFaithfulVerify(
            baselineLogicalWidth: 1600, baselineLogicalHeight: 400,
            scale: 1.005, offsetX: 0, offsetY: 0, baselinePaint: paint
        )
        let constraint = annotation(id: "A1", rect: (1000, 100, 500, 200), doNotChange: true)
        let corrected = try await ConformanceEngine().grade(
            annotations: [constraint], baseline: baseline, verify: verify,
            alignment: aligned(confidence: 1, scale: 1.005)
        )
        let uncorrected = try await ConformanceEngine().grade(
            annotations: [constraint], baseline: baseline, verify: verify,
            alignment: aligned(confidence: 1, scale: 1)
        )
        XCTAssertNotEqual(corrected.first?.verdict, .violated,
                          "a sub-percent density difference must still be registered")
        XCTAssertEqual(uncorrected.first?.verdict, .violated,
                       "the fixture must expose the accumulated drift when scale is ignored")
    }

    /// 診断: 一様色（全面 blue）の faithful 2× upscale。内容に空間構造がないので、
    /// たとえ crop 原点/範囲が scale 補正されず content がずれても、どこを切っても blue=一致。
    /// これが .satisfied なら「resample 自体は偽差分を作らない」。
    /// テクスチャ版（次節）が .violated に倒れるなら、原因は resample ではなく
    /// **scale 補正なしの crop による content 位置ずれ**だと特定できる。
    func testDiagnostic_UniformColor_Faithful2xUpscale_DoNotChange_IsSatisfied() async throws {
        let region = (40, 40, 120, 100)
        let baseline = makeImage(logicalWidth: 240, logicalHeight: 200, scale: 1) { _, _ in self.blue }
        let verify = makeImage(logicalWidth: 240, logicalHeight: 200, scale: 2) { _, _ in self.blue }
        let constraint = annotation(id: "A1", rect: region, doNotChange: true)

        let verdicts = try await ConformanceEngine().grade(
            annotations: [constraint], baseline: baseline, verify: verify,
            alignment: aligned(confidence: 0.95, scale: 2.0)
        )
        XCTAssertEqual(verdicts[0].verdict, .satisfied,
                       "uniform-color 2× upscale must be satisfied (ratio=\(verdicts[0].changedPixelRatio)); isolates resample from misalignment")
    }

    // MARK: - Display P3 content: resample and baseline crop share one colour space

    /// macOS のスクリーンショットは Display P3 タグ付きが標準。sRGB 外の高彩度色を含む同一内容の
    /// 2× verify でも、resample 経路（verify 側だけ通る）が baseline クロップと別の色空間を経由すると
    /// 値がずれて未変更の doNotChange が偽差分になる。両経路が DiffEngine と同じ sRGB へ一度だけ
    /// 変換されることを確認する。
    func testDoNotChange_DisplayP3Faithful2xUpscale_IsSatisfied() async throws {
        let region = (40, 40, 120, 100)
        let p3Red: (UInt8, UInt8, UInt8) = (255, 0, 0)
        let p3Green: (UInt8, UInt8, UInt8) = (0, 255, 0)
        let paint: (Int, Int) -> (UInt8, UInt8, UInt8) = { x, y in
            ((x / 4 + y / 4) % 2 == 0) ? p3Red : p3Green
        }
        let baseline = makeImage(logicalWidth: 240, logicalHeight: 200, scale: 1,
                                 colorSpaceName: CGColorSpace.displayP3, paint: paint)
        let verify = makeImage(logicalWidth: 240, logicalHeight: 200, scale: 2,
                               colorSpaceName: CGColorSpace.displayP3, paint: paint)
        let constraint = annotation(id: "A1", rect: region, doNotChange: true)

        let verdicts = try await ConformanceEngine().grade(
            annotations: [constraint], baseline: baseline, verify: verify,
            alignment: aligned(confidence: 0.95, scale: 2.0)
        )
        XCTAssertEqual(verdicts[0].verdict, .satisfied,
                       "identical P3 content at 2x must not differ after resampling (ratio=\(verdicts[0].changedPixelRatio))")
        XCTAssertLessThan(verdicts[0].changedPixelRatio, 0.02)
    }

    // MARK: - S6.1/S6.2 — doNotChange over faithful 2× upscale → .satisfied (historical bug #1 guard)

    /// 歴史的バグ #1 のコア回帰: baseline と「同一内容を 2.0× にした verify」を doNotChange 注釈で
    /// 採点する。resampling が scale を正規化するので、内容は変わっていない → `.satisfied`。
    /// 偽 `.violated` は絶対に許されない。一様色ではなく高周波テクスチャで検出力を高める。
    func testDoNotChange_Faithful2xUpscale_IsSatisfied_NeverViolated() async throws {
        let region = (40, 40, 120, 100)
        let baseline = makeImage(logicalWidth: 240, logicalHeight: 200, scale: 1, paint: texturePaint)
        // verify = baseline と同一論理内容を 2× 実ピクセルで描いた faithful upscale。
        let verify = makeImage(logicalWidth: 240, logicalHeight: 200, scale: 2, paint: texturePaint)
        let constraint = annotation(id: "A1", rect: region, doNotChange: true)

        let verdicts = try await ConformanceEngine().grade(
            annotations: [constraint], baseline: baseline, verify: verify,
            alignment: aligned(confidence: 0.95, scale: 2.0)
        )
        XCTAssertNotEqual(verdicts[0].verdict, .violated,
                          "GUARDRAIL: faithful 2× upscale of identical content must NEVER be false-violated (historical bug #1)")
        XCTAssertEqual(verdicts[0].verdict, .satisfied,
                       "resampling normalizes scale → unchanged doNotChange region is .satisfied (ratio=\(verdicts[0].changedPixelRatio))")
        XCTAssertLessThan(verdicts[0].changedPixelRatio, 0.10,
                          "true changedPixelRatio for a faithful upscale must be low (no fabricated change)")
    }

    /// change 注釈版の安全側: 同一内容の 2× upscale では change は本来 .violated（変えろと言ったのに
    /// 変わっていない）になりうるが、resampling パスが「変化を捏造して .satisfied」にしてはならない。
    /// 重要なのは scale パスが偽の変化を作らないこと → ここでは .satisfied であってはならない。
    func testChange_Faithful2xUpscale_DoesNotFabricateChange() async throws {
        let region = (40, 40, 120, 100)
        let baseline = makeImage(logicalWidth: 240, logicalHeight: 200, scale: 1, paint: texturePaint)
        let verify = makeImage(logicalWidth: 240, logicalHeight: 200, scale: 2, paint: texturePaint)
        let change = annotation(id: "A1", rect: region, doNotChange: false)

        let verdicts = try await ConformanceEngine().grade(
            annotations: [change], baseline: baseline, verify: verify,
            alignment: aligned(confidence: 0.95, scale: 2.0)
        )
        // 内容が変わっていないので change を .satisfied にする = 変化の捏造。許されない。
        XCTAssertNotEqual(verdicts[0].verdict, .satisfied,
                          "scale path must not FABRICATE change: unchanged 2× content cannot satisfy a change annotation")
    }

    // MARK: - S6.3 — genuinely changed region at scale=2.0 → .satisfied (coverage proof)

    /// 真に変化した領域（baseline は青、verify は同領域が赤）を 2.0× で採点。
    /// resample 後に変化が正しく検出され、change 注釈は `.satisfied`。アンチトートロジー:
    /// これが通ることで S6.1/S6.2 の .satisfied が「常に satisfied を返すだけ」ではないと示す。
    func testChange_GenuinelyChangedAtScale2_IsSatisfied() async throws {
        let region = (40, 40, 120, 100)
        let baseline = makeImage(logicalWidth: 240, logicalHeight: 200, scale: 1) { _, _ in self.blue }
        // verify は 2× かつ region 内を赤に変える（真の変化）。
        let verify = makeImage(logicalWidth: 240, logicalHeight: 200, scale: 2) { x, y in
            self.inRect(x, y, region) ? self.red : self.blue
        }
        let change = annotation(id: "A1", rect: region, doNotChange: false)

        let verdicts = try await ConformanceEngine().grade(
            annotations: [change], baseline: baseline, verify: verify,
            alignment: aligned(confidence: 0.95, scale: 2.0)
        )
        XCTAssertEqual(verdicts[0].verdict, .satisfied,
                       "a genuinely changed region at scale=2.0 must grade .satisfied post-resample (ratio=\(verdicts[0].changedPixelRatio))")
        XCTAssertGreaterThan(verdicts[0].changedPixelRatio, 0.10,
                             "post-resample changedPixelRatio for a real change must exceed upperRatio")
    }

    /// 対称の doNotChange 版: 真に変化した領域を doNotChange で採点 → 正当な `.violated`。
    /// これは偽陽性ではない（本当に変わっている）。resample 後も違反検出が機能することの証明。
    func testDoNotChange_GenuinelyChangedAtScale2_IsViolated() async throws {
        let region = (40, 40, 120, 100)
        let baseline = makeImage(logicalWidth: 240, logicalHeight: 200, scale: 1) { _, _ in self.blue }
        let verify = makeImage(logicalWidth: 240, logicalHeight: 200, scale: 2) { x, y in
            self.inRect(x, y, region) ? self.red : self.blue
        }
        let constraint = annotation(id: "A1", rect: region, doNotChange: true)

        let verdicts = try await ConformanceEngine().grade(
            annotations: [constraint], baseline: baseline, verify: verify,
            alignment: aligned(confidence: 0.95, scale: 2.0)
        )
        XCTAssertEqual(verdicts[0].verdict, .violated,
                       "a doNotChange region that genuinely changed at scale=2.0 is a legitimate violation post-resample")
    }

    // MARK: - S7.1 — low confidence at any scale → .unclear

    /// confidence < minimumConfidence は scale=2.0 でも無条件 `.unclear`。
    /// change が未変化（本来 .violated 相当）でも決して偽 `.violated` に倒れない。
    func testLowConfidence_AtScale2_ForcesUnclear_NeverViolated() async throws {
        let region = (40, 40, 120, 100)
        let baseline = makeImage(logicalWidth: 240, logicalHeight: 200, scale: 1, paint: texturePaint)
        let verify = makeImage(logicalWidth: 240, logicalHeight: 200, scale: 2, paint: texturePaint)
        let change = annotation(id: "A1", rect: region, doNotChange: false)

        let verdicts = try await ConformanceEngine().grade(
            annotations: [change], baseline: baseline, verify: verify,
            alignment: aligned(confidence: AlignmentEstimator.minimumConfidence - 0.25, scale: 2.0)
        )
        XCTAssertEqual(verdicts[0].verdict, .unclear,
                       "below-threshold confidence at scale=2.0 must force .unclear")
        XCTAssertNotEqual(verdicts[0].verdict, .violated)
    }

    // MARK: - S7.2 — scale beyond cap (maxScaleRatio=2.5) with high confidence → .unclear

    /// scale=3.0（cap 2.5 超過）は高 confidence でも `.unclear`。補間が信頼できないため採点放棄。
    func testScaleAboveCap_HighConfidence_IsUnclear_NeverViolated() async throws {
        let region = (40, 40, 120, 100)
        let baseline = makeImage(logicalWidth: 240, logicalHeight: 200, scale: 1, paint: texturePaint)
        let verify = makeImage(logicalWidth: 240, logicalHeight: 200, scale: 3, paint: texturePaint)
        let constraint = annotation(id: "A1", rect: region, doNotChange: true)

        let verdicts = try await ConformanceEngine().grade(
            annotations: [constraint], baseline: baseline, verify: verify,
            alignment: aligned(confidence: 0.95, scale: 3.0)
        )
        XCTAssertEqual(verdicts[0].verdict, .unclear,
                       "scale=3.0 exceeds maxScaleRatio cap (2.5) → .unclear")
        XCTAssertNotEqual(verdicts[0].verdict, .violated)
    }

    /// 逆方向の cap 超過 scale=0.3（= 1/0.3 ≈ 3.33 > 2.5）も `.unclear`。
    func testScaleBelowReciprocalCap_HighConfidence_IsUnclear() async throws {
        let region = (40, 40, 120, 100)
        let baseline = makeImage(logicalWidth: 240, logicalHeight: 200, scale: 1, paint: texturePaint)
        let verify = makeImage(logicalWidth: 240, logicalHeight: 200, scale: 1, paint: texturePaint)
        let constraint = annotation(id: "A1", rect: region, doNotChange: true)

        let verdicts = try await ConformanceEngine().grade(
            annotations: [constraint], baseline: baseline, verify: verify,
            alignment: aligned(confidence: 0.95, scale: 0.3)
        )
        XCTAssertEqual(verdicts[0].verdict, .unclear,
                       "scale=0.3 (1/0.3 ≈ 3.33 > maxScaleRatio) → .unclear")
        XCTAssertNotEqual(verdicts[0].verdict, .violated)
    }

    /// cap 境界の内側 scale=2.0（標準 Retina）は採点可能であることを cap テストと対で確認。
    /// 上の cap 超過テストがタウトロジー（常に .unclear）でないことの担保。
    func testScaleAtRetina2_WithinCap_IsGradable() async throws {
        let region = (40, 40, 120, 100)
        let baseline = makeImage(logicalWidth: 240, logicalHeight: 200, scale: 1, paint: texturePaint)
        let verify = makeImage(logicalWidth: 240, logicalHeight: 200, scale: 2, paint: texturePaint)
        let constraint = annotation(id: "A1", rect: region, doNotChange: true)

        let verdicts = try await ConformanceEngine().grade(
            annotations: [constraint], baseline: baseline, verify: verify,
            alignment: aligned(confidence: 0.95, scale: 2.0)
        )
        XCTAssertNotEqual(verdicts[0].verdict, .unclear,
                          "scale=2.0 is inside the cap and identical content is gradable (anti-tautology vs cap tests)")
    }

    // MARK: - S7.3 — overlap loss at scale → .unclear (non-gradable)

    /// scale が cap 内でも、注釈領域が verify 画像外（重なり喪失）なら採点不能 → `.unclear`。
    /// 観測できていないので決して偽 `.violated` にしない。
    func testScale2_OverlapLoss_OutOfBounds_IsUnclear() async throws {
        let baseline = makeImage(logicalWidth: 120, logicalHeight: 100, scale: 1, paint: texturePaint)
        let verify = makeImage(logicalWidth: 120, logicalHeight: 100, scale: 2, paint: texturePaint)
        // baseline 境界外の矩形 → クランプ後幅 0 → ratio nil → .unclear。
        let ann = annotation(id: "A1", rect: (500, 500, 80, 80), doNotChange: false)

        let verdicts = try await ConformanceEngine().grade(
            annotations: [ann], baseline: baseline, verify: verify,
            alignment: aligned(confidence: 0.95, scale: 2.0)
        )
        XCTAssertEqual(verdicts[0].verdict, .unclear,
                       "out-of-bounds (overlap loss) region at scale=2.0 is non-gradable → .unclear")
        XCTAssertNotEqual(verdicts[0].verdict, .violated)
    }

    // MARK: - S7.4 — same-scale (1.0) path unregressed by resampling introduction

    /// 等寸（scale=1.0）パスは resampling を一切挟まないので従来挙動が不変であること。
    /// change が真に変化 → .satisfied、doNotChange が未変化 → .satisfied、
    /// change が未変化 → .violated（正当）。3 つの基本契約を同一 fixture で確認。
    func testSameScale10_PathUnchanged() async throws {
        let region = (40, 40, 120, 100)
        let baseline = makeImage(logicalWidth: 240, logicalHeight: 200, scale: 1) { _, _ in self.blue }
        let changedVerify = makeImage(logicalWidth: 240, logicalHeight: 200, scale: 1) { x, y in
            self.inRect(x, y, region) ? self.red : self.blue
        }
        let unchangedVerify = makeImage(logicalWidth: 240, logicalHeight: 200, scale: 1) { _, _ in self.blue }

        let change = annotation(id: "A1", rect: region, doNotChange: false)
        let constraint = annotation(id: "A2", rect: region, doNotChange: true)

        // change + 真の変化 → satisfied
        let v1 = try await ConformanceEngine().grade(
            annotations: [change], baseline: baseline, verify: changedVerify,
            alignment: aligned(confidence: 0.95, scale: 1.0)
        )
        XCTAssertEqual(v1[0].verdict, .satisfied, "scale=1.0 change+changed → satisfied (unregressed)")

        // doNotChange + 未変化 → satisfied
        let v2 = try await ConformanceEngine().grade(
            annotations: [constraint], baseline: baseline, verify: unchangedVerify,
            alignment: aligned(confidence: 0.95, scale: 1.0)
        )
        XCTAssertEqual(v2[0].verdict, .satisfied, "scale=1.0 doNotChange+unchanged → satisfied (unregressed)")

        // change + 未変化 → violated（正当）
        let v3 = try await ConformanceEngine().grade(
            annotations: [change], baseline: baseline, verify: unchangedVerify,
            alignment: aligned(confidence: 0.95, scale: 1.0)
        )
        XCTAssertEqual(v3[0].verdict, .violated, "scale=1.0 change+unchanged → violated (unregressed)")
    }

    // MARK: - S8 — fractional scale ∧ fractional offset (judge CRITICAL-1 false-.violated repro)

    /// CRITICAL repro: faithful identical 高周波テクスチャを scale=1.5, offset=(3.3,2.7) で doNotChange 採点。
    /// 内容は完全に同一（faithful resample）なので、決して偽 `.violated` を出してはならない。
    /// 非可逆な非対称丸めで verify/baseline の crop 幅比が scale とずれると、resample の cellwidth が
    /// scale からずれ、far-edge で per-column registration drift が蓄積して偽差分を捏造する（judge CRITICAL-1）。
    /// 修正前は RED（.violated）、修正後は GREEN（.satisfied または .unclear、ただし .violated は不可）。
    func testFractionalScale15_FractionalOffset_Faithful_NeverViolated() async throws {
        let region = (40, 40, 120, 100)
        let baseline = makeImage(logicalWidth: 240, logicalHeight: 200, scale: 1, paint: texturePaint)
        let verify = makeFaithfulVerify(
            baselineLogicalWidth: 240, baselineLogicalHeight: 200,
            scale: 1.5, offsetX: 3.3, offsetY: 2.7,
            baselinePaint: texturePaint
        )
        let constraint = annotation(id: "A1", rect: region, doNotChange: true)

        let verdicts = try await ConformanceEngine().grade(
            annotations: [constraint], baseline: baseline, verify: verify,
            alignment: aligned(confidence: 0.95, scale: 1.5, offsetX: 3.3, offsetY: 2.7)
        )
        XCTAssertNotEqual(verdicts[0].verdict, .violated,
                          "GUARDRAIL: faithful fractional-scale+fractional-offset content must NEVER be false-violated (judge CRITICAL-1, ratio=\(verdicts[0].changedPixelRatio))")
    }

    /// scaled path + nonzero offset + 真の変化 → `.satisfied`。
    /// shared-registration 修正が「すべてを拒否する」のではなく真の変化を依然検出することの証明
    /// （アンチトートロジー: S8.1 の non-.violated が単なる全拒否でないことを担保）。
    func testFractionalScale15_FractionalOffset_GenuineChange_IsSatisfied() async throws {
        let region = (40, 40, 120, 100)
        let baseline = makeImage(logicalWidth: 240, logicalHeight: 200, scale: 1) { _, _ in self.blue }
        // verify は faithful な 1.5× だが region 内（baseline 論理座標）を赤に変える（真の変化）。
        let verify = makeFaithfulVerify(
            baselineLogicalWidth: 240, baselineLogicalHeight: 200,
            scale: 1.5, offsetX: 3.3, offsetY: 2.7,
            baselinePaint: { _, _ in self.blue },
            override: { lx, ly in self.inRect(lx, ly, region) ? self.red : nil }
        )
        let change = annotation(id: "A1", rect: region, doNotChange: false)

        let verdicts = try await ConformanceEngine().grade(
            annotations: [change], baseline: baseline, verify: verify,
            alignment: aligned(confidence: 0.95, scale: 1.5, offsetX: 3.3, offsetY: 2.7)
        )
        XCTAssertEqual(verdicts[0].verdict, .satisfied,
                       "shared-registration must still detect a genuine change at fractional scale+offset (ratio=\(verdicts[0].changedPixelRatio))")
    }

    /// near-1 の fractional scale（1.05 と 0.95）+ fractional offset の faithful 内容は決して偽 `.violated`。
    func testFractionalScale_Near1_FractionalOffset_Faithful_NeverViolated() async throws {
        let region = (40, 40, 120, 100)
        let baseline = makeImage(logicalWidth: 240, logicalHeight: 200, scale: 1, paint: texturePaint)
        let constraint = annotation(id: "A1", rect: region, doNotChange: true)

        for s in [1.05, 0.95] {
            let verify = makeFaithfulVerify(
                baselineLogicalWidth: 240, baselineLogicalHeight: 200,
                scale: s, offsetX: 2.3, offsetY: 1.7,
                baselinePaint: texturePaint
            )
            let verdicts = try await ConformanceEngine().grade(
                annotations: [constraint], baseline: baseline, verify: verify,
                alignment: aligned(confidence: 0.95, scale: s, offsetX: 2.3, offsetY: 1.7)
            )
            XCTAssertNotEqual(verdicts[0].verdict, .violated,
                              "GUARDRAIL: faithful scale=\(s)+offset content must NEVER be false-violated (ratio=\(verdicts[0].changedPixelRatio))")
        }
    }
}
