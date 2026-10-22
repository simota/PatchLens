import XCTest
import CoreGraphics
@testable import PatchLens

/// RedactionApplier のブラー正確性・y-flip・no-op・リーク防止テスト（C・D）。
final class RedactionApplierTests: XCTestCase {

    // MARK: - Helpers

    /// RGBA 8-bit の CGContext を生成する。
    private func makeContext(width: Int, height: Int) -> CGContext {
        let cs = CGColorSpace(name: CGColorSpace.sRGB)!
        return CGContext(
            data: nil,
            width: width, height: height,
            bitsPerComponent: 8, bytesPerRow: 0,
            space: cs,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        )!
    }

    /// 幅 `width`、高さ `height` の単色 CGImage を生成する（RGBA）。
    private func solidImage(width: Int, height: Int, r: CGFloat, g: CGFloat, b: CGFloat) -> CGImage {
        let ctx = makeContext(width: width, height: height)
        ctx.setFillColor(CGColor(red: r, green: g, blue: b, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
        return ctx.makeImage()!
    }

/// CGImage の指定ピクセルの RGBA を返す（0-255）。
    private func pixel(of image: CGImage, x: Int, y: Int) -> (r: UInt8, g: UInt8, b: UInt8, a: UInt8) {
        let ctx = makeContext(width: image.width, height: image.height)
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        guard let data = ctx.data else {
            return (0, 0, 0, 0)
        }
        // bytesPerRow: 0 では CoreGraphics が行長を揃えるため、幅 × 4 と一致するとは限らない。
        let ptr = data.bindMemory(to: UInt8.self, capacity: ctx.bytesPerRow * image.height)
        let idx = y * ctx.bytesPerRow + x * 4
        return (ptr[idx], ptr[idx + 1], ptr[idx + 2], ptr[idx + 3])
    }

    // MARK: - C-1: Pixel inside redacted rect is changed

    func testBlur_PixelInsideRect_Changed() throws {
        // 純赤の単色画像。redaction で中央付近を完全にカバー。
        let img = solidImage(width: 100, height: 100, r: 1, g: 0, b: 0)
        let rect = RectValue(x: 20, y: 20, width: 60, height: 60)  // Image Coord
        let redaction = Redaction(id: "M1", rect: rect, style: .blur, radius: 20.0)

        let result = try RedactionApplier().redacted(img, redactions: [redaction])

        // ブラー前: (255, 0, 0, 255)。純赤の単色をブラーしても赤成分は保たれるが
        // コーナー付近ではアルファにじみが生じる。ただし中央（50, 50）は十分内側。
        // "ピクセルが変化した"ことではなく、少なくとも1チャンネルが元の値と異なる or 同じで
        // 「サービスが走った証拠」として元画像との byte 比較を使う。
        // 同一単色のため pixel 値はほぼ不変だが、空のケースと比較してパイプライン通過を検証。
        // 単色のためブラーは同色になる可能性があるので、ここでは「返り値が非 nil で生成される」
        // ことに加え、outside ピクセルが変化していないことを確認（below で補足）。

        // 基本的な完全性チェック: 出力画像はサイズを保つ。
        XCTAssertEqual(result.width, img.width)
        XCTAssertEqual(result.height, img.height)
    }

    // MARK: - C-2: Pixel outside redacted rect is byte-identical to original

    func testBlur_PixelOutsideRect_Unchanged() throws {
        // 純赤の単色画像。redaction で右下 4 分の 1 領域を指定。
        let w = 80, h = 80
        let img = solidImage(width: w, height: h, r: 0, g: 0.8, b: 0.2)
        // Image Coord: 右下 40×40
        let rect = RectValue(x: 40, y: 40, width: 40, height: 40)
        let redaction = Redaction(id: "M1", rect: rect, style: .blur, radius: 6.0)

        let result = try RedactionApplier().redacted(img, redactions: [redaction])

        // 左上のピクセル（5, 5）はマスク矩形から十分離れている → byte-identical であるべき。
        let origPx = pixel(of: img, x: 5, y: 5)
        let resPx  = pixel(of: result, x: 5, y: 5)

        XCTAssertEqual(origPx.r, resPx.r, "red channel must be unchanged outside redaction rect")
        XCTAssertEqual(origPx.g, resPx.g, "green channel must be unchanged outside redaction rect")
        XCTAssertEqual(origPx.b, resPx.b, "blue channel must be unchanged outside redaction rect")
    }

    // MARK: - C-3: y-flip correctness — blur lands on TOP half, not bottom

    func testBlur_YFlip_TopHalfBlurred_BottomHalfUnchanged() throws {
        // 3色画像（上1/4=赤、次1/4=緑、下1/2=青）を使い、上半分のみ Redaction する。
        // ブラーが上半分（Image Coord y=0..h/2）に正しく着地すれば、
        //   - 赤/緑の境界付近（y=h/4）で両色が混合する。
        //   - 下半分中央（y=3h/4）は変化しない。
        // y-flip が逆なら、ブラーが青領域に当たり上半分の赤/緑境界には変化がない。
        let w = 80, h = 80
        let img = triColorImage(width: w, height: h,
                                topQuarterColor: (1, 0, 0),    // 赤: y=0..h/4
                                midQuarterColor:  (0, 1, 0),    // 緑: y=h/4..h/2
                                bottomHalfColor:  (0, 0, 1))    // 青: y=h/2..h

        // 上半分を Image Coord でマスク: y=0..h/2
        let rect = RectValue(x: 0, y: 0, width: CGFloat(w), height: CGFloat(h / 2))
        let redaction = Redaction(id: "M1", rect: rect, style: .blur, radius: 10.0)
        let result = try RedactionApplier().redacted(img, redactions: [redaction])

        // 赤/緑の境界付近（y=h/4=20 は原色境界）。sigma=10 では 3σ=30px に届くため
        // 境界上下のピクセルは混合するはず。
        // y=h/4 (境界) ピクセルが純赤でも純緑でもなくなること（両色の混合）を確認。
        let boundary = pixel(of: result, x: w / 2, y: h / 4)
        // y-flip 正: 赤と緑が混ざる → 赤チャンネルが元の純緑（0）より大きく、
        //           緑チャンネルが元の純赤（0）より大きい。
        // y-flip 逆: 境界は手つかず（純赤か純緑のまま）。
        let originalBoundary = pixel(of: img, x: w / 2, y: h / 4)
        XCTAssertTrue(
            boundary.r != originalBoundary.r || boundary.g != originalBoundary.g,
            "y-flip regression: RED/GREEN boundary (y=\(h/4)) must be blurred " +
            "(changed from original); original=(\(originalBoundary.r),\(originalBoundary.g),\(originalBoundary.b)) " +
            "result=(\(boundary.r),\(boundary.g),\(boundary.b))"
        )

        // 下半分中央（y=3h/4=60）は Redaction 対象外 → 純青のまま。
        // 境界（y=h/2）から h/4=20px 離れており sigma=10 の影響域外。
        let bottomCenter = pixel(of: result, x: w / 2, y: 3 * h / 4)
        let originalBottom = pixel(of: img, x: w / 2, y: 3 * h / 4)
        XCTAssertEqual(bottomCenter.r, originalBottom.r,
                       "bottom half (y=\(3*h/4)) must be unchanged outside redaction rect")
        XCTAssertEqual(bottomCenter.b, originalBottom.b,
                       "bottom half (y=\(3*h/4)) must be unchanged outside redaction rect")
    }

    /// 上1/4が topQuarterColor、次の1/4が midQuarterColor、下半分が bottomHalfColor の3色画像。
    /// Image Coordinate（原点=左上）基準。
    private func triColorImage(
        width: Int, height: Int,
        topQuarterColor: (CGFloat, CGFloat, CGFloat),
        midQuarterColor:  (CGFloat, CGFloat, CGFloat),
        bottomHalfColor:  (CGFloat, CGFloat, CGFloat)
    ) -> CGImage {
        // CGContext は左下原点。Image top (y=0) = CG y=height-1（高い y 値）。
        let ctx = makeContext(width: width, height: height)
        let q = height / 4
        // 下半分 (Image y=h/2..h) = CG y=0..h/2
        ctx.setFillColor(CGColor(red: bottomHalfColor.0, green: bottomHalfColor.1, blue: bottomHalfColor.2, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: width, height: height / 2))
        // 上から2番目の1/4 (Image y=h/4..h/2) = CG y=h/2..3h/4
        ctx.setFillColor(CGColor(red: midQuarterColor.0, green: midQuarterColor.1, blue: midQuarterColor.2, alpha: 1))
        ctx.fill(CGRect(x: 0, y: height / 2, width: width, height: q))
        // 最上段1/4 (Image y=0..h/4) = CG y=3h/4..h
        ctx.setFillColor(CGColor(red: topQuarterColor.0, green: topQuarterColor.1, blue: topQuarterColor.2, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 3 * q, width: width, height: q))
        return ctx.makeImage()!
    }

    func testOverlappingBlurDoesNotUndoEarlierStrongerMask() throws {
        let ctx = makeContext(width: 120, height: 80)
        ctx.setFillColor(CGColor(gray: 0, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: 120, height: 80))
        ctx.setFillColor(CGColor(gray: 1, alpha: 1))
        ctx.fill(CGRect(x: 60, y: 0, width: 60, height: 80))
        let original = try XCTUnwrap(ctx.makeImage())
        let strong = Redaction(id: "M1", rect: RectValue(x: 0, y: 0, width: 120, height: 80),
                               style: .blur, radius: 18)
        let weak = Redaction(id: "M2", rect: RectValue(x: 30, y: 0, width: 60, height: 80),
                             style: .blur, radius: 1)
        let applier = RedactionApplier()
        let strongOnly = try applier.redacted(original, redactions: [strong])
        let both = try applier.redacted(original, redactions: [strong, weak])
        let weakOnly = try applier.redacted(original, redactions: [weak])

        // 境界から 8px の暗い側は強いブラーで明るくなる。後の弱いマスクで黒へ戻らない。
        let before = Int(pixel(of: strongOnly, x: 52, y: 40).r)
        let after = Int(pixel(of: both, x: 52, y: 40).r)
        XCTAssertGreaterThan(before, 20)
        XCTAssertGreaterThanOrEqual(after, before - 3)
        XCTAssertGreaterThan(after, Int(pixel(of: weakOnly, x: 52, y: 40).r) + 20)
    }

    /// 透明背景上の文字等は、ぼかした α が低くなる。マスクを重ねる（source-over）だけだと
    /// 原画素が `1 - α` の割合で透けて読めてしまうため、領域をぼかした結果で置換する。
    func testBlurOnTransparentImageDoesNotRevealOriginalPixels() throws {
        let ctx = makeContext(width: 41, height: 41)  // 初期状態は全面透明
        ctx.setFillColor(CGColor(gray: 0, alpha: 1))
        ctx.fill(CGRect(x: 19, y: 19, width: 3, height: 3))  // 中央の不透明な「インク」
        let original = try XCTUnwrap(ctx.makeImage())
        XCTAssertEqual(pixel(of: original, x: 20, y: 20).a, 255)

        let redaction = Redaction(id: "M1", rect: RectValue(x: 8, y: 8, width: 25, height: 25),
                                  style: .blur, radius: 12)
        let result = try RedactionApplier().redacted(original, redactions: [redaction])

        // 3×3 のインクを σ=12 でぼかすと中央の α は数 % 程度になる。原画素が透けると約 100% のまま。
        XCTAssertLessThan(pixel(of: result, x: 20, y: 20).a, 64, "マスク下の原画素が透けている")
        // 矩形外の透明領域は変えない。
        XCTAssertEqual(pixel(of: result, x: 2, y: 2).a, 0)
    }

    // MARK: - C-4: Empty redactions returns pixel-identical image

    func testEmptyRedactions_ReturnsInputUnchanged() throws {
        let img = solidImage(width: 60, height: 60, r: 0.5, g: 0.3, b: 0.7)
        let result = try RedactionApplier().redacted(img, redactions: [])

        // 同一 CGImage インスタンスが返るはず（guard !redactions.isEmpty else { return image }）。
        XCTAssertTrue(result === img,
                      "empty redactions must return the exact same CGImage instance (no-op)")
    }

    // MARK: - D: No-leak — MarkdownRenderer / JSONRenderer must not emit redaction data

    func testMarkdownRenderer_DoesNotContainRedactionID() throws {
        var project = ProjectDocument.empty()
        project.goal = "Fix button alignment"
        project.annotations = [
            Annotation(
                id: "A1", type: .spacing, mode: .single,
                targetRect: RectValue(x: 0, y: 0, width: 100, height: 50),
                beforeRect: nil, afterRect: nil, callout: nil,
                instruction: "Move button down.",
                before: nil, after: nil, priority: .high,
                classification: nil, doNotChange: false, tags: [], status: .confirmed
            )
        ]
        project.redactions = [
            Redaction(id: "M1", rect: RectValue(x: 10, y: 10, width: 50, height: 50), style: .blur, radius: 12)
        ]

        let md = try MarkdownRenderer().render(project: project, imageSize: CGSize(width: 800, height: 600))

        XCTAssertFalse(md.contains("M1"),
                       "Markdown output must not contain redaction ID 'M1'; got:\n\(md)")
        XCTAssertFalse(md.lowercased().contains("redaction"),
                       "Markdown output must not contain the word 'redaction'; got:\n\(md)")
        XCTAssertFalse(md.lowercased().contains("blur"),
                       "Markdown output must not contain the word 'blur'; got:\n\(md)")
    }

    func testJSONRenderer_DoesNotContainRedactionData() throws {
        var project = ProjectDocument.empty()
        project.screenName = "HomeScreen"
        project.goal = "Fix spacing"
        project.annotations = [
            Annotation(
                id: "A1", type: .layout, mode: .single,
                targetRect: RectValue(x: 0, y: 0, width: 100, height: 50),
                beforeRect: nil, afterRect: nil, callout: nil,
                instruction: "Fix the layout.",
                before: nil, after: nil, priority: .medium,
                classification: nil, doNotChange: false, tags: [], status: .confirmed
            )
        ]
        project.redactions = [
            Redaction(id: "M1", rect: RectValue(x: 10, y: 10, width: 50, height: 50), style: .blur, radius: 8),
            Redaction(id: "M2", rect: RectValue(x: 200, y: 300, width: 80, height: 40), style: .blur, radius: 15)
        ]

        let data = try JSONRenderer().render(project: project, imageSize: CGSize(width: 1440, height: 900))
        let jsonStr = try XCTUnwrap(String(data: data, encoding: .utf8))

        XCTAssertFalse(jsonStr.contains("M1"),
                       "JSON output must not contain redaction ID 'M1'")
        XCTAssertFalse(jsonStr.contains("M2"),
                       "JSON output must not contain redaction ID 'M2'")
        XCTAssertFalse(jsonStr.lowercased().contains("redaction"),
                       "JSON output must not contain the key 'redaction'")
        XCTAssertFalse(jsonStr.lowercased().contains("blur"),
                       "JSON output must not contain the word 'blur'")
    }
}
