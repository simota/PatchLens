import XCTest
import CoreGraphics
@testable import PatchLens

/// Conformance Pass の敵対的エッジケース。
///
/// 製品上の #1 不変条件: **エンジンは決して偽陽性の `.violated` を出さない**。
/// 誤った「違反」判定はユーザーの信頼を破壊する。ここでは境界 confidence・
/// 曖昧帯比率・画像外オフセット・非ゼロ offset 登録・複数注釈独立採点を
/// 攻撃的に突き、`.violated` が漏れ出さないことと登録算術の健全性を検証する。
final class ConformanceGuardrailTests: XCTestCase {

    // MARK: - Image builder (OOM-safe single pass)

    /// 単一バッファに 1 パスで書き込む（compose 連鎖の OOM を避ける）。
    /// `paint(x, y)` が領域内の RGB を返す。
    private func makeImage(width: Int, height: Int,
                          paint: (Int, Int) -> (UInt8, UInt8, UInt8)) -> CGImage {
        let bpp = 4, bytesPerRow = width * bpp
        var buf = [UInt8](repeating: 0, count: height * bytesPerRow)
        for y in 0..<height {
            for x in 0..<width {
                let i = y * bytesPerRow + x * bpp
                let c = paint(x, y)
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

    private let blue: (UInt8, UInt8, UInt8) = (51, 102, 204)
    private let red: (UInt8, UInt8, UInt8) = (255, 0, 0)

    private func inRect(_ x: Int, _ y: Int, _ r: (Int, Int, Int, Int)) -> Bool {
        x >= r.0 && x < r.0 + r.2 && y >= r.1 && y < r.1 + r.3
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

    private func aligned(confidence: Double, offsetX: CGFloat = 0, offsetY: CGFloat = 0,
                         scale: Double = 1.0) -> AlignmentResult {
        AlignmentResult(offset: PointValue(x: offsetX, y: offsetY), scale: scale, confidence: confidence)
    }

    // MARK: - 1. Adversarial guardrail: borderline confidence

    /// confidence == minimumConfidence は信頼側（`>=`）。実際に変化した change 注釈は satisfied。
    /// 偽陽性 violated ではないことも確認する。
    func testConfidenceExactlyAtThreshold_IsTreatedConfident() async throws {
        let region = (x: 80, y: 60, w: 120, h: 90)
        let baseline = makeImage(width: 360, height: 280) { _, _ in self.blue }
        let verify = makeImage(width: 360, height: 280) { x, y in
            self.inRect(x, y, region) ? self.red : self.blue
        }
        let ann = annotation(id: "A1", rect: region, doNotChange: false)

        let verdicts = try await ConformanceEngine().grade(
            annotations: [ann], baseline: baseline, verify: verify,
            alignment: aligned(confidence: AlignmentEstimator.minimumConfidence)
        )
        XCTAssertEqual(verdicts[0].verdict, .satisfied,
                       "confidence == minimumConfidence must be treated as confident (>=)")
    }

    /// confidence が threshold 直下 → 無条件 unclear。change が未変化（本来 violated 相当）でも
    /// 決して violated に倒れてはならない。
    func testConfidenceJustBelowThreshold_ForcesUnclear_NeverViolated() async throws {
        let region = (x: 80, y: 60, w: 120, h: 90)
        let img = makeImage(width: 360, height: 280) { _, _ in self.blue } // 完全未変化
        let ann = annotation(id: "A1", rect: region, doNotChange: false)

        let verdicts = try await ConformanceEngine().grade(
            annotations: [ann], baseline: img, verify: img,
            alignment: aligned(confidence: AlignmentEstimator.minimumConfidence - 0.0001)
        )
        XCTAssertEqual(verdicts[0].verdict, .unclear,
                       "confidence just below threshold must force .unclear")
        XCTAssertNotEqual(verdicts[0].verdict, .violated,
                          "GUARDRAIL: low confidence must NEVER yield a false .violated")
    }

    // MARK: - 1b. Ambiguous changedPixelRatio band → unclear, never violated

    /// doNotChange 注釈で変化比率が曖昧帯（lower..upper の間）に入るケース。
    /// これは最も危険な偽陽性経路: 「変えるな」領域がわずかに動いた → 軽率に violated を出すと信頼を失う。
    /// 曖昧帯では必ず unclear に倒し、violated を出さないこと。
    func testDoNotChange_AmbiguousBandRatio_IsUnclear_NeverViolated() async throws {
        // base/upper の間 ~5% 程度の変化を作る: 領域の一部だけを変える。
        // 注釈領域 100x100=10000px のうち ~5% (約 22x22) を変える。
        let region = (x: 100, y: 100, w: 100, h: 100)
        let smallChange = (x: 100, y: 100, w: 22, h: 22) // ~4.8% of region
        let baseline = makeImage(width: 400, height: 320) { _, _ in self.blue }
        let verify = makeImage(width: 400, height: 320) { x, y in
            self.inRect(x, y, smallChange) ? self.red : self.blue
        }
        let ann = annotation(id: "A1", rect: region, doNotChange: true)

        let verdicts = try await ConformanceEngine().grade(
            annotations: [ann], baseline: baseline, verify: verify,
            alignment: aligned(confidence: 0.95)
        )
        let r = verdicts[0].changedPixelRatio
        // 比率が実際に曖昧帯に入っていることを前提とした主張（タウトロジー回避）。
        if r > 0.02 && r < 0.10 {
            XCTAssertEqual(verdicts[0].verdict, .unclear,
                           "ambiguous-band ratio (\(r)) for doNotChange must be .unclear, never .violated")
        }
        XCTAssertNotEqual(verdicts[0].verdict, .violated,
                          "GUARDRAIL: a borderline doNotChange change must NOT be falsely accused as .violated")
    }

    /// change 注釈で曖昧帯。これも violated にしてはならない（軽微な変化を「未変更」と決めつけない）。
    func testChange_AmbiguousBandRatio_IsUnclear_NeverViolated() async throws {
        let region = (x: 100, y: 100, w: 100, h: 100)
        let smallChange = (x: 100, y: 100, w: 22, h: 22)
        let baseline = makeImage(width: 400, height: 320) { _, _ in self.blue }
        let verify = makeImage(width: 400, height: 320) { x, y in
            self.inRect(x, y, smallChange) ? self.red : self.blue
        }
        let ann = annotation(id: "A1", rect: region, doNotChange: false)

        let verdicts = try await ConformanceEngine().grade(
            annotations: [ann], baseline: baseline, verify: verify,
            alignment: aligned(confidence: 0.95)
        )
        let r = verdicts[0].changedPixelRatio
        if r > 0.02 && r < 0.10 {
            XCTAssertEqual(verdicts[0].verdict, .unclear,
                           "ambiguous-band ratio (\(r)) for change must be .unclear")
        }
        XCTAssertNotEqual(verdicts[0].verdict, .violated)
    }

    // MARK: - 2. Registration math: non-zero offset recovers the correct region

    /// verify が +offset だけずれた像。registration 規約 baseline(p) ≡ verify(p − offset) に従い、
    /// エンジンが offset 補正して「同じ領域」を比較できれば doNotChange は satisfied になる。
    /// もし offset を無視（または符号反転）すると、ずれた背景同士を比べて偽 violated が出る。
    func testNonZeroOffset_RegistersRegion_DoNotChangeSatisfied() async throws {
        let shiftX = 10, shiftY = 6
        let landmark = (x: 60, y: 50, w: 40, h: 40)
        // baseline: 一意ランドマーク入りの構造。
        let baseline = makeImage(width: 320, height: 260) { x, y in
            self.inRect(x, y, landmark) ? self.red : self.blue
        }
        // verify: baseline 全体を (+shift) 平行移動した像。verify(x,y)=baseline(x-shift,y-shift)。
        let verify = makeImage(width: 320, height: 260) { x, y in
            self.inRect(x - shiftX, y - shiftY, landmark) ? self.red : self.blue
        }
        // 注釈はランドマークを囲む。doNotChange: 内容は変わっていない（並進だけ）。
        let ann = annotation(id: "A1", rect: landmark, doNotChange: true)
        // registration offset = -shift（verify を baseline に戻す並進）。
        let alignment = aligned(confidence: 0.95,
                                offsetX: CGFloat(-shiftX), offsetY: CGFloat(-shiftY))

        let verdicts = try await ConformanceEngine().grade(
            annotations: [ann], baseline: baseline, verify: verify, alignment: alignment
        )
        XCTAssertEqual(verdicts[0].verdict, .satisfied,
                       "offset-corrected comparison of a translated-but-unchanged region must be satisfied")
        XCTAssertLessThan(verdicts[0].changedPixelRatio, 0.02,
                          "after offset correction the registered region must match")
    }

    /// 反例ガード: 同じ並進ペアで offset=0（登録失敗を模擬）だと、ずれた領域同士を比べて
    /// 高い変化比率になる。これにより上のテストがタウトロジーでないことを担保する。
    func testTranslatedPair_WithoutOffsetCorrection_ShowsHighRatio() async throws {
        let shiftX = 10, shiftY = 6
        let landmark = (x: 60, y: 50, w: 40, h: 40)
        let baseline = makeImage(width: 320, height: 260) { x, y in
            self.inRect(x, y, landmark) ? self.red : self.blue
        }
        let verify = makeImage(width: 320, height: 260) { x, y in
            self.inRect(x - shiftX, y - shiftY, landmark) ? self.red : self.blue
        }
        let ann = annotation(id: "A1", rect: landmark, doNotChange: true)

        let verdicts = try await ConformanceEngine().grade(
            annotations: [ann], baseline: baseline, verify: verify,
            alignment: aligned(confidence: 0.95, offsetX: 0, offsetY: 0)
        )
        // offset 補正なしならランドマークがずれて大きく変化 → ratio は無視できないはず。
        XCTAssertGreaterThan(verdicts[0].changedPixelRatio, 0.10,
                             "without offset correction the translated landmark must register as changed (anti-tautology guard)")
    }

    // MARK: - 2b. Offset pushes annotation rect fully off-image → graceful, no crash/false-violated

    /// オフセットが注釈領域を verify 画像の外へ完全に押し出すケース。
    /// clampedPair が nil → ratio 0。index-out-of-bounds でクラッシュしないこと、
    /// かつ change/doNotChange のいずれでも偽 violated を出さないことを確認する。
    func testOffsetPushesRegionFullyOffImage_NoCrash_NoFalseViolated() async throws {
        let region = (x: 10, y: 10, w: 60, h: 60)
        let baseline = makeImage(width: 200, height: 160) { _, _ in self.blue }
        let verify = makeImage(width: 200, height: 160) { _, _ in self.blue }
        // 巨大な負オフセット: verify 側クロップ原点が大きく負 → 重なりゼロ。
        let alignment = aligned(confidence: 0.95, offsetX: 100000, offsetY: 100000)

        let change = annotation(id: "A1", rect: region, doNotChange: false)
        let constraint = annotation(id: "A2", rect: region, doNotChange: true)

        let verdicts = try await ConformanceEngine().grade(
            annotations: [change, constraint], baseline: baseline, verify: verify, alignment: alignment
        )
        XCTAssertEqual(verdicts.count, 2)
        for v in verdicts {
            XCTAssertNotEqual(v.verdict, .violated,
                              "a region pushed off-image must never yield a false .violated (\(v.annotationID))")
        }
    }

    /// 注釈領域そのものが画像外（baseline 境界外）でも graceful にスキップ／非クラッシュ。
    func testAnnotationRectOutsideImageBounds_DoesNotCrash() async throws {
        let baseline = makeImage(width: 120, height: 100) { _, _ in self.blue }
        let verify = makeImage(width: 120, height: 100) { _, _ in self.blue }
        // 画像右下の外側に完全にはみ出す矩形。
        let ann = annotation(id: "A1", rect: (500, 500, 80, 80), doNotChange: false)

        let verdicts = try await ConformanceEngine().grade(
            annotations: [ann], baseline: baseline, verify: verify,
            alignment: aligned(confidence: 0.95)
        )
        // クランプ後幅 0 → ratio nil（採点不能）→ ガードレールで .unclear。
        // 観測できていないので決して violated にはしない。
        XCTAssertEqual(verdicts.count, 1)
        XCTAssertNotEqual(verdicts.first?.verdict, .violated,
                          "unscorable (out-of-bounds) region must never be false-violated")
    }

    // MARK: - 2b. Scale guardrail: in-cap scale is now gradable (§1.5), never false .violated

    func testInvalidRegistrationValues_AreUnclearWithoutIntegerConversionTraps() async throws {
        let image = makeImage(width: 32, height: 32) { _, _ in self.blue }
        let ann = annotation(id: "A1", rect: (0, 0, 32, 32), doNotChange: false)
        let invalidAlignments = [
            aligned(confidence: 1, scale: 0),
            aligned(confidence: 1, scale: .nan),
            aligned(confidence: 1, scale: .infinity),
            aligned(confidence: 1, scale: Double.leastNonzeroMagnitude),
            aligned(confidence: 1, offsetX: .nan),
            aligned(confidence: 1, offsetY: .infinity),
            aligned(confidence: 1, offsetX: CGFloat.greatestFiniteMagnitude),
            aligned(confidence: 1, offsetY: -CGFloat.greatestFiniteMagnitude, scale: 2)
        ]

        for alignment in invalidAlignments {
            let verdicts = try await ConformanceEngine().grade(
                annotations: [ann], baseline: image, verify: image, alignment: alignment
            )
            XCTAssertEqual(verdicts.first?.verdict, .unclear, "invalid alignment: \(alignment)")
            XCTAssertEqual(verdicts.first?.changedPixelRatio, 0)
        }
    }

    func testInvalidRegionValues_AreUnclearWithoutIntegerConversionTraps() async throws {
        let image = makeImage(width: 32, height: 32) { _, _ in self.blue }
        let invalidRects = [
            RectValue(x: .nan, y: 0, width: 32, height: 32),
            RectValue(x: 0, y: .infinity, width: 32, height: 32),
            RectValue(x: CGFloat.greatestFiniteMagnitude, y: 0, width: 32, height: 32),
            RectValue(x: -CGFloat.greatestFiniteMagnitude, y: 0, width: 32, height: 32),
            RectValue(x: 0, y: 0, width: .infinity, height: 32),
            RectValue(x: 1, y: 0, width: -1, height: 32)
        ]

        for rect in invalidRects {
            var ann = annotation(id: "A1", rect: (0, 0, 32, 32), doNotChange: false)
            ann.targetRect = rect
            let verdicts = try await ConformanceEngine().grade(
                annotations: [ann], baseline: image, verify: image, alignment: aligned(confidence: 1)
            )
            XCTAssertEqual(verdicts.first?.verdict, .unclear, "invalid rect: \(rect)")
        }
    }

    func testRegionMostlyOutsideBaseline_IsUnclearEvenWhenVisibleSliverMatches() async throws {
        let image = makeImage(width: 32, height: 32) { _, _ in self.blue }
        let change = annotation(id: "A1", rect: (30, 0, 100, 32), doNotChange: false)
        let constraint = annotation(id: "A2", rect: (-98, 0, 100, 32), doNotChange: true)
        let verdicts = try await ConformanceEngine().grade(
            annotations: [change, constraint], baseline: image, verify: image,
            alignment: aligned(confidence: 1)
        )
        XCTAssertEqual(verdicts.map(\.verdict), [.unclear, .unclear])
    }

    func testOverlapFractionIncludesClippingAtBothImageBoundaries() async throws {
        let image = makeImage(width: 64, height: 64) { _, _ in self.blue }
        let change = annotation(id: "A1", rect: (-40, 0, 100, 32), doNotChange: false)
        for scale in [1.0, 2.0] {
            let verdicts = try await ConformanceEngine().grade(
                annotations: [change], baseline: image, verify: image,
                alignment: aligned(confidence: 1, offsetX: 20, scale: scale)
            )
            XCTAssertEqual(verdicts.first?.verdict, .unclear,
                           "combined clipping leaves less than half of the requested region at scale \(scale)")
        }
    }

    /// §1.5 scale-aware resampling 後の契約。推定器が高 confidence で cap 内 scale（1.05）を返すと、
    /// エンジンは verify クロップを baseline 寸法へ resample して採点する。同一内容 fixture では
    /// doNotChange 領域は `.satisfied`（旧契約の無条件 `.unclear` ではない）。
    /// 不変条件は維持: 決して偽陽性 `.violated` を出さない。
    /// アンチトートロジー: 同一 fixture を scale 1.0 + 実変化にすると正しく違反判定される。
    func testScaleMismatch_InCap_IsGradable_NeverViolated() async throws {
        let region = (40, 40, 120, 120)
        // baseline / verify は同一内容（青一色）。resample 後も一致する。
        let baseline = makeImage(width: 240, height: 200) { _, _ in self.blue }
        let verify = makeImage(width: 240, height: 200) { _, _ in self.blue }
        let constraint = annotation(id: "A1", rect: region, doNotChange: true)

        let scaled = try await ConformanceEngine().grade(
            annotations: [constraint], baseline: baseline, verify: verify,
            alignment: aligned(confidence: 0.95, scale: 1.05)
        )
        XCTAssertEqual(scaled.first?.verdict, .satisfied,
                       "in-cap scale (1.05) over identical content is now gradable as .satisfied (§1.5)")
        XCTAssertNotEqual(scaled.first?.verdict, .violated,
                          "scale-aware resampling must never yield a false .violated")

        // アンチトートロジー: 同 fixture を scale 1.0 + 実変化 → 正当な violated。
        let changedVerify = makeImage(width: 240, height: 200) { x, y in
            self.inRect(x, y, region) ? self.red : self.blue
        }
        let atUnitScale = try await ConformanceEngine().grade(
            annotations: [constraint], baseline: baseline, verify: changedVerify,
            alignment: aligned(confidence: 0.95, scale: 1.0)
        )
        XCTAssertEqual(atUnitScale.first?.verdict, .violated,
                       "at scale 1.0 a truly changed do-not-change region must still grade .violated")
    }

    // MARK: - 3. Multi-annotation: overlapping rects graded independently

    /// 重なる 2 注釈を独立採点する。1 つは doNotChange（未変化領域）、もう 1 つは change（変化領域）。
    /// 各々が自領域の内容だけで判定され、互いに干渉しないこと。
    func testOverlappingDoNotChangeAndChange_GradedIndependently() async throws {
        // changeRegion は変化させる。constraintRegion は changeRegion と重なるが、
        // constraint 自身の大部分は未変化のままにする。
        let changeRegion = (x: 200, y: 120, w: 100, h: 80)    // ここを赤に
        let constraintRegion = (x: 40, y: 40, w: 120, h: 120) // 未変化（青のまま）
        let baseline = makeImage(width: 400, height: 320) { _, _ in self.blue }
        let verify = makeImage(width: 400, height: 320) { x, y in
            self.inRect(x, y, changeRegion) ? self.red : self.blue
        }
        let change = annotation(id: "A1", rect: changeRegion, doNotChange: false)
        let constraint = annotation(id: "A2", rect: constraintRegion, doNotChange: true)

        let verdicts = try await ConformanceEngine().grade(
            annotations: [change, constraint], baseline: baseline, verify: verify,
            alignment: aligned(confidence: 0.95)
        )
        let byID = Dictionary(uniqueKeysWithValues: verdicts.map { ($0.annotationID, $0) })
        XCTAssertEqual(byID["A1"]?.verdict, .satisfied,
                       "the change region actually changed → satisfied, independent of the constraint")
        XCTAssertEqual(byID["A2"]?.verdict, .satisfied,
                       "the untouched do-not-change region → satisfied, independent of the change")
    }

    /// 同一画像内で「change が満たされ」かつ「doNotChange が違反する」混在ケースの独立性。
    /// doNotChange が真に大きく変化したときだけ violated になることを確認（正当な violated は許容）。
    func testChangeSatisfied_AndDoNotChangeViolated_Independently() async throws {
        let changeRegion = (x: 220, y: 40, w: 120, h: 100)
        let constraintRegion = (x: 40, y: 40, w: 120, h: 100)
        let baseline = makeImage(width: 400, height: 220) { _, _ in self.blue }
        // 両領域を変化させる: change にとっては期待通り、doNotChange にとっては違反。
        let verify = makeImage(width: 400, height: 220) { x, y in
            (self.inRect(x, y, changeRegion) || self.inRect(x, y, constraintRegion)) ? self.red : self.blue
        }
        let change = annotation(id: "A1", rect: changeRegion, doNotChange: false)
        let constraint = annotation(id: "A2", rect: constraintRegion, doNotChange: true)

        let verdicts = try await ConformanceEngine().grade(
            annotations: [change, constraint], baseline: baseline, verify: verify,
            alignment: aligned(confidence: 0.95)
        )
        let byID = Dictionary(uniqueKeysWithValues: verdicts.map { ($0.annotationID, $0) })
        XCTAssertEqual(byID["A1"]?.verdict, .satisfied)
        XCTAssertEqual(byID["A2"]?.verdict, .violated,
                       "a do-not-change region that genuinely changed above threshold is a legitimate violation")
    }

    // MARK: - 4. Error / empty paths

    func testEmptyAnnotations_YieldsNoVerdicts() async throws {
        let img = makeImage(width: 100, height: 100) { _, _ in self.blue }
        let verdicts = try await ConformanceEngine().grade(
            annotations: [], baseline: img, verify: img, alignment: aligned(confidence: 0.95)
        )
        XCTAssertTrue(verdicts.isEmpty, "no annotations → no verdicts (no crash)")
    }

    /// rect を一切持たない注釈（targetRect/afterRect とも nil）はスキップされる。
    func testAnnotationWithoutRect_IsSkipped() async throws {
        let img = makeImage(width: 100, height: 100) { _, _ in self.blue }
        var ann = annotation(id: "A1", rect: (0, 0, 10, 10), doNotChange: false)
        ann.targetRect = nil
        ann.afterRect = nil

        let verdicts = try await ConformanceEngine().grade(
            annotations: [ann], baseline: img, verify: img, alignment: aligned(confidence: 0.95)
        )
        XCTAssertTrue(verdicts.isEmpty, "rect-less annotations are unscorable and must be skipped")
    }

    // MARK: - Manual offset fallback

    /// 信頼できない自動推定の scale を手動オフセットで採点に流さない。高さが違う（異方的な）
    /// ペアでは等方な密度比を決められないため、confidence を据え置いて全領域 unclear にする。
    func testManualOffset_DoesNotTrustScaleOfUnconfidentEstimate() {
        let automatic = AlignmentResult(offset: PointValue(x: 0, y: 0), scale: 1.83, confidence: 0)
        let result = ConformancePassRunner.applyingManualOffset(
            PointValue(x: 0, y: 1), to: automatic,
            baselineSize: CGSize(width: 1440, height: 900),
            verifySize: CGSize(width: 1440, height: 2400)
        )
        XCTAssertFalse(AlignmentEstimator.isConfident(result),
                       "an anisotropic pair has no trustworthy scale, so the pass must stay unclear")
        XCTAssertEqual(result.offset, PointValue(x: 0, y: 1))
    }

    /// 同寸・等倍密度のペアでは、自動推定が不安定でも寸法から m を決めて手動オフセットで採点できる。
    func testManualOffset_UsesFrameDensityWhenEstimateIsUnconfident() {
        let sameSize = ConformancePassRunner.applyingManualOffset(
            PointValue(x: -12, y: 0),
            to: AlignmentResult(offset: PointValue(x: 0, y: 0), scale: 0.909, confidence: 0.1),
            baselineSize: CGSize(width: 1440, height: 900),
            verifySize: CGSize(width: 1440, height: 900)
        )
        XCTAssertEqual(sameSize.scale, 1.0, "the scale of the losing estimate must not be reused")
        XCTAssertEqual(sameSize.confidence, AlignmentEstimator.minimumConfidence)
        XCTAssertEqual(sameSize.offset, PointValue(x: -12, y: 0))

        let retina = ConformancePassRunner.applyingManualOffset(
            PointValue(x: 3, y: 0),
            to: AlignmentResult(offset: PointValue(x: 0, y: 0), scale: 1.5, confidence: 0.2),
            baselineSize: CGSize(width: 1440, height: 900),
            verifySize: CGSize(width: 2880, height: 1800)
        )
        XCTAssertEqual(retina.scale, 2.0)
        XCTAssertTrue(AlignmentEstimator.isConfident(retina))
    }

    /// 信頼できる自動推定では scale と confidence を引き継ぎ、offset だけを置き換える。
    func testManualOffset_KeepsConfidentEstimateScale() {
        let automatic = AlignmentResult(offset: PointValue(x: -37, y: 0), scale: 2.0, confidence: 0.9)
        let result = ConformancePassRunner.applyingManualOffset(
            PointValue(x: -36, y: 0), to: automatic,
            baselineSize: CGSize(width: 1440, height: 900),
            verifySize: CGSize(width: 2900, height: 1800)
        )
        XCTAssertEqual(result, AlignmentResult(offset: PointValue(x: -36, y: 0), scale: 2.0, confidence: 0.9))
    }
}
