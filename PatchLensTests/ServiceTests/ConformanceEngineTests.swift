import XCTest
import CoreGraphics
@testable import PatchLens

/// ConformanceEngine の領域単位採点。
/// satisfied（change が変化）/ violated（doNotChange が変化）/ unclear（低 confidence）を検証する。
final class ConformanceEngineTests: XCTestCase {

    // MARK: - Image builder (OOM-safe single pass)

    private func makeImage(width: Int, height: Int,
                           base: (UInt8, UInt8, UInt8),
                           rect: (x: Int, y: Int, w: Int, h: Int)? = nil,
                           rectColor: (UInt8, UInt8, UInt8) = (255, 0, 0)) -> CGImage {
        let bpp = 4, bytesPerRow = width * bpp
        var buf = [UInt8](repeating: 0, count: height * bytesPerRow)
        for y in 0..<height {
            for x in 0..<width {
                let i = y * bytesPerRow + x * bpp
                var c = base
                if let r = rect, x >= r.x, x < r.x + r.w, y >= r.y, y < r.y + r.h { c = rectColor }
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

    private let highConfidence = AlignmentResult(offset: PointValue(x: 0, y: 0), scale: 1.0, confidence: 0.95)

    // MARK: - satisfied: change region actually changed

    func testChangeRegionChanged_IsSatisfied() async throws {
        let region = (x: 100, y: 100, w: 120, h: 80)
        let baseline = makeImage(width: 400, height: 300, base: blue)
        let verify = makeImage(width: 400, height: 300, base: blue, rect: region)
        let ann = annotation(id: "A1", rect: region, doNotChange: false)

        let verdicts = try await ConformanceEngine().grade(
            annotations: [ann], baseline: baseline, verify: verify, alignment: highConfidence
        )

        XCTAssertEqual(verdicts.count, 1)
        XCTAssertEqual(verdicts[0].annotationID, "A1")
        XCTAssertEqual(verdicts[0].verdict, .satisfied,
                       "a change region that actually changed must be satisfied")
        XCTAssertEqual(verdicts[0].source, .auto)
        XCTAssertGreaterThan(verdicts[0].changedPixelRatio, 0.1)
    }

    // MARK: - violated: change region did NOT change

    func testChangeRegionUnchanged_IsViolated() async throws {
        let region = (x: 100, y: 100, w: 120, h: 80)
        let img = makeImage(width: 400, height: 300, base: blue)
        let ann = annotation(id: "A2", rect: region, doNotChange: false)

        let verdicts = try await ConformanceEngine().grade(
            annotations: [ann], baseline: img, verify: img, alignment: highConfidence
        )

        XCTAssertEqual(verdicts[0].verdict, .violated,
                       "a change region that did not change must be violated")
        XCTAssertLessThan(verdicts[0].changedPixelRatio, 0.02)
    }

    // MARK: - violated: doNotChange region changed

    func testDoNotChangeRegionChanged_IsViolated() async throws {
        let region = (x: 50, y: 50, w: 100, h: 100)
        let baseline = makeImage(width: 400, height: 300, base: blue)
        let verify = makeImage(width: 400, height: 300, base: blue, rect: region)
        let ann = annotation(id: "A3", rect: region, doNotChange: true)

        let verdicts = try await ConformanceEngine().grade(
            annotations: [ann], baseline: baseline, verify: verify, alignment: highConfidence
        )

        XCTAssertEqual(verdicts[0].verdict, .violated,
                       "a do-not-change region that changed must be violated")
    }

    // MARK: - satisfied: doNotChange region untouched

    func testDoNotChangeRegionUntouched_IsSatisfied() async throws {
        let region = (x: 50, y: 50, w: 100, h: 100)
        let img = makeImage(width: 400, height: 300, base: blue)
        let ann = annotation(id: "A4", rect: region, doNotChange: true)

        let verdicts = try await ConformanceEngine().grade(
            annotations: [ann], baseline: img, verify: img, alignment: highConfidence
        )

        XCTAssertEqual(verdicts[0].verdict, .satisfied,
                       "an untouched do-not-change region must be satisfied")
    }

    // MARK: - unclear guardrail: low alignment confidence never yields .violated

    func testLowConfidence_ForcesUnclear_NeverViolated() async throws {
        let region = (x: 100, y: 100, w: 120, h: 80)
        // A change region that did NOT change would normally be .violated — but low
        // confidence must override to .unclear (the load-bearing guardrail).
        let img = makeImage(width: 400, height: 300, base: blue)
        let ann = annotation(id: "A5", rect: region, doNotChange: false)
        let lowConfidence = AlignmentResult(offset: PointValue(x: 0, y: 0), scale: 1.0,
                                            confidence: AlignmentEstimator.minimumConfidence - 0.1)

        let verdicts = try await ConformanceEngine().grade(
            annotations: [ann], baseline: img, verify: img, alignment: lowConfidence
        )

        XCTAssertEqual(verdicts[0].verdict, .unclear,
                       "below-threshold confidence must force .unclear, never .violated")
        XCTAssertNotEqual(verdicts[0].verdict, .violated)
    }

    func testLowConfidence_RecordsZeroRatio() async throws {
        // 信頼度不足の位置合わせで測った変化量を、unclear の根拠値として残さない（schema: 採点不能なら 0）。
        let region = (x: 100, y: 100, w: 120, h: 80)
        let baseline = makeImage(width: 400, height: 300, base: blue)
        let verify = makeImage(width: 400, height: 300, base: blue, rect: (100, 100, 120, 80))
        let ann = annotation(id: "A5", rect: region, doNotChange: false)
        let lowConfidence = AlignmentResult(offset: PointValue(x: 0, y: 0), scale: 1.0,
                                            confidence: AlignmentEstimator.minimumConfidence - 0.1)

        let verdicts = try await ConformanceEngine().grade(
            annotations: [ann], baseline: baseline, verify: verify, alignment: lowConfidence
        )

        XCTAssertEqual(verdicts[0].verdict, .unclear)
        XCTAssertEqual(verdicts[0].changedPixelRatio, 0,
                       "a ratio measured under a rejected alignment must not be reported as evidence")
    }

    // MARK: - region-scoped: a change OUTSIDE the annotation rect does not affect it

    func testChangeOutsideRegion_DoesNotSatisfyChangeAnnotation() async throws {
        // 注釈は左上にあるが、変化は右下にのみ起きる → 領域スコープなら未変化=violated。
        let annRegion = (x: 20, y: 20, w: 80, h: 60)
        let baseline = makeImage(width: 400, height: 300, base: blue)
        let verify = makeImage(width: 400, height: 300, base: blue, rect: (260, 200, 100, 80))
        let ann = annotation(id: "A6", rect: annRegion, doNotChange: false)

        let verdicts = try await ConformanceEngine().grade(
            annotations: [ann], baseline: baseline, verify: verify, alignment: highConfidence
        )

        XCTAssertEqual(verdicts[0].verdict, .violated,
                       "region-scoped grading must ignore changes outside the annotation rect")
    }

    // MARK: - region fallback: afterRect → targetRect → beforeRect (remove-type canonical shape)

    /// `type=remove` の正準形（`SampleProjectGeneratorTests` の A3 参照）は afterRect/targetRect が
    /// nil で beforeRect のみを持つ（除去後の要素に「after 側の位置」は定義できないため）。
    /// `region(for:)` が beforeRect にフォールバックしないと、この最も代表的な remove 注釈が
    /// 常に無言で verdicts から脱落する（`testAnnotationWithoutRect_IsSkipped` とは違い、
    /// この注釈は有効な矩形を 1 つ持っている点が異なる — スキップは正しくない）。
    func testRemoveAnnotationWithOnlyBeforeRect_IsGraded_NotSkipped() async throws {
        let region = (x: 40, y: 680, w: 200, h: 60)
        let baseline = makeImage(width: 400, height: 800, base: blue)
        let verify = makeImage(width: 400, height: 800, base: blue, rect: region)
        var ann = annotation(id: "A3", rect: region, doNotChange: false)
        ann.type = .remove
        ann.targetRect = nil
        ann.afterRect = nil
        ann.beforeRect = RectValue(x: CGFloat(region.x), y: CGFloat(region.y),
                                   width: CGFloat(region.w), height: CGFloat(region.h))

        let verdicts = try await ConformanceEngine().grade(
            annotations: [ann], baseline: baseline, verify: verify, alignment: highConfidence
        )

        XCTAssertEqual(verdicts.count, 1,
                       "a remove-type annotation with only beforeRect must still be graded, not silently dropped")
        XCTAssertEqual(verdicts[0].annotationID, "A3")
        XCTAssertEqual(verdicts[0].verdict, .satisfied,
                       "beforeRect fallback must resolve to the correct region and detect the genuine change there")
    }

    /// アンチトートロジー: beforeRect フォールバックが領域スコープを守ること（beforeRect 領域外の
    /// 変化には反応しない）。正しい矩形が使われている証明であり、単に「常に satisfied」ではない。
    func testRemoveAnnotationWithOnlyBeforeRect_IsRegionScoped_NotWholeImage() async throws {
        let region = (x: 40, y: 680, w: 200, h: 60)
        let baseline = makeImage(width: 400, height: 800, base: blue)
        // 変化は beforeRect の外（画像上部）にのみ起きる。
        let verify = makeImage(width: 400, height: 800, base: blue, rect: (x: 10, y: 10, w: 50, h: 50))
        var ann = annotation(id: "A3", rect: region, doNotChange: false)
        ann.type = .remove
        ann.targetRect = nil
        ann.afterRect = nil
        ann.beforeRect = RectValue(x: CGFloat(region.x), y: CGFloat(region.y),
                                   width: CGFloat(region.w), height: CGFloat(region.h))

        let verdicts = try await ConformanceEngine().grade(
            annotations: [ann], baseline: baseline, verify: verify, alignment: highConfidence
        )

        XCTAssertEqual(verdicts.count, 1)
        XCTAssertEqual(verdicts[0].verdict, .violated,
                       "beforeRect fallback must scope grading to beforeRect, not the whole image")
    }

    /// 優先順位の回帰防止: afterRect がある場合は beforeRect より優先される
    /// （docs/spec/15「`afterRect`（無ければ `targetRect`、それも無ければ `beforeRect`）」）。
    func testRegionPriority_AfterRectWinsOverBeforeRect() async throws {
        let afterRegion = (x: 10, y: 10, w: 40, h: 40)
        let beforeRegion = (x: 200, y: 200, w: 40, h: 40)
        let baseline = makeImage(width: 400, height: 300, base: blue)
        // 変化は afterRect 位置にのみ起きる。beforeRect が誤って優先されていれば violated になる。
        let verify = makeImage(width: 400, height: 300, base: blue, rect: afterRegion)
        var ann = annotation(id: "A1", rect: afterRegion, doNotChange: false)
        ann.targetRect = nil
        ann.afterRect = RectValue(x: CGFloat(afterRegion.x), y: CGFloat(afterRegion.y),
                                  width: CGFloat(afterRegion.w), height: CGFloat(afterRegion.h))
        ann.beforeRect = RectValue(x: CGFloat(beforeRegion.x), y: CGFloat(beforeRegion.y),
                                   width: CGFloat(beforeRegion.w), height: CGFloat(beforeRegion.h))

        let verdicts = try await ConformanceEngine().grade(
            annotations: [ann], baseline: baseline, verify: verify, alignment: highConfidence
        )

        XCTAssertEqual(verdicts[0].verdict, .satisfied,
                       "afterRect must take priority over beforeRect when both are present")
    }

    // MARK: - non-action notes are not graded (docs/spec/07, 15)

    /// 非アクションの note は採点しない。change として採点すると、エージェントが正しく
    /// 手を付けなかった領域が violated（CLI exit 1）になる。
    func testNoteAnnotation_IsNotGraded() async throws {
        let region = (100, 100, 120, 80)
        let img = makeImage(width: 400, height: 300, base: blue)
        var note = annotation(id: "A1", rect: region, doNotChange: false)
        note.type = .note
        let change = annotation(id: "A2", rect: region, doNotChange: false)

        let verdicts = try await ConformanceEngine().grade(
            annotations: [note, change], baseline: img, verify: img, alignment: highConfidence
        )

        XCTAssertEqual(verdicts.map(\.annotationID), ["A2"],
                       "a non-action note must not receive a verdict; other annotations are still graded")
    }

    /// doNotChange を持つ note は保護領域として従来どおり採点する。
    func testNoteWithDoNotChange_IsStillGraded() async throws {
        let region = (100, 100, 120, 80)
        let img = makeImage(width: 400, height: 300, base: blue)
        var note = annotation(id: "A1", rect: region, doNotChange: true)
        note.type = .note

        let verdicts = try await ConformanceEngine().grade(
            annotations: [note], baseline: img, verify: img, alignment: highConfidence
        )

        XCTAssertEqual(verdicts.map(\.verdict), [.satisfied])
    }
}
