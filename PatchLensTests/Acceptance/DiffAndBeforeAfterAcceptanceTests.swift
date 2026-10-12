import XCTest
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers
@testable import PatchLens

/// マイルストーン2（before/after + DiffEngine）の不変受け入れテスト。
/// ループ中 sha256 で固定される。production 実装側を変更して green にすること。
final class DiffAndBeforeAfterAcceptanceTests: XCTestCase {

    // MARK: - Helpers

    /// RGBA バッファから CGImage を生成。`rect` 指定時はその矩形を別色で塗る（行優先・左上原点）。
    private func makeImage(width: Int, height: Int,
                           base: (UInt8, UInt8, UInt8),
                           rect: (x: Int, y: Int, w: Int, h: Int)? = nil,
                           rectColor: (UInt8, UInt8, UInt8) = (255, 0, 0),
                           uniformDelta: Int = 0) -> CGImage {
        let bpp = 4
        let bytesPerRow = width * bpp
        var buf = [UInt8](repeating: 0, count: height * bytesPerRow)
        func clamp(_ v: Int) -> UInt8 { UInt8(max(0, min(255, v))) }
        for y in 0..<height {
            for x in 0..<width {
                let i = y * bytesPerRow + x * bpp
                var c = base
                if let r = rect, x >= r.x, x < r.x + r.w, y >= r.y, y < r.y + r.h {
                    c = rectColor
                }
                buf[i]     = clamp(Int(c.0) + uniformDelta)
                buf[i + 1] = clamp(Int(c.1) + uniformDelta)
                buf[i + 2] = clamp(Int(c.2) + uniformDelta)
                buf[i + 3] = 255
            }
        }
        let cs = CGColorSpace(name: CGColorSpace.sRGB)!
        let ctx = buf.withUnsafeMutableBytes { ptr -> CGContext in
            CGContext(data: ptr.baseAddress, width: width, height: height,
                      bitsPerComponent: 8, bytesPerRow: bytesPerRow, space: cs,
                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        }
        return ctx.makeImage()!
    }

    private func writePNG(_ image: CGImage, name: String) throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("\(name)-\(UUID().uuidString).png")
        let dest = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil)!
        CGImageDestinationAddImage(dest, image, nil)
        guard CGImageDestinationFinalize(dest) else { throw NSError(domain: "png", code: 1) }
        return url
    }

    private let baseBlue: (UInt8, UInt8, UInt8) = (51, 102, 204)

    // MARK: - AC8

    func testAC8_IdenticalImagesProduceNoDiff() async throws {
        let img = makeImage(width: 400, height: 300, base: baseBlue)
        let groups = try await DiffEngine().detectDiffs(before: img, after: img, options: .default)
        XCTAssertEqual(groups.count, 0, "identical images must yield no diff groups")
    }

    // MARK: - AC9

    func testAC9_LocalizedChangeIsDetectedAndLocalized() async throws {
        let w = 800, h = 600
        let changed = (x: 200, y: 150, w: 100, h: 60)
        let before = makeImage(width: w, height: h, base: baseBlue)
        let after  = makeImage(width: w, height: h, base: baseBlue, rect: changed)

        let groups = try await DiffEngine().detectDiffs(before: before, after: after, options: .default)

        XCTAssertGreaterThanOrEqual(groups.count, 1, "localized change must be detected")

        let validClasses: Set<String> = ["added", "removed", "changed", "unknown"]
        var coveredArea = 0.0
        for g in groups {
            XCTAssertTrue(validClasses.contains(g.classification), "unexpected classification: \(g.classification)")
            XCTAssertGreaterThan(g.diffPixels, 0)
            guard let r = g.afterRect ?? g.beforeRect else { return XCTFail("group has no rect") }
            XCTAssertGreaterThanOrEqual(r.x, 0)
            XCTAssertGreaterThanOrEqual(r.y, 0)
            XCTAssertLessThanOrEqual(r.x + r.width, CGFloat(w))
            XCTAssertLessThanOrEqual(r.y + r.height, CGFloat(h))
            coveredArea += Double(r.width * r.height)
        }
        // 局所性: 変更領域(6000px)相当を捉えつつ、全画像(480000px)の半分未満であること
        let changedArea = Double(changed.w * changed.h)
        XCTAssertGreaterThan(coveredArea, changedArea * 0.3, "should cover the change region")
        XCTAssertLessThan(coveredArea, Double(w * h) * 0.5, "must not flag the whole image (false positive)")
    }

    // MARK: - AC10

    func testAC10_SubThresholdChangeIsIgnored() async throws {
        let before = makeImage(width: 400, height: 300, base: baseBlue)
        // 全画素を +5（colorThreshold=24 未満）— ノイズ相当
        let after  = makeImage(width: 400, height: 300, base: baseBlue, uniformDelta: 5)
        let groups = try await DiffEngine().detectDiffs(before: before, after: after, options: .default)
        XCTAssertEqual(groups.count, 0, "sub-threshold uniform shift must be ignored")
    }

    // MARK: - AC11

    @MainActor
    func testAC11_LoadBeforeAndAfterImages() async throws {
        let beforeURL = try writePNG(makeImage(width: 320, height: 240, base: baseBlue), name: "before")
        let afterURL  = try writePNG(makeImage(width: 320, height: 240, base: baseBlue,
                                               rect: (10, 10, 40, 40)), name: "after")
        let vm = ProjectViewModel(project: .empty(mode: .beforeAfter))
        try await vm.loadImage(at: beforeURL, as: .before)
        try await vm.loadImage(at: afterURL, as: .after)

        XCTAssertEqual(vm.project.images.count, 2)
        XCTAssertNotNil(vm.image(for: .before))
        XCTAssertNotNil(vm.image(for: .after))
    }

    // MARK: - AC12

    @MainActor
    func testAC12_AcceptDiffGroupCreatesBeforeAfterAnnotation() throws {
        let vm = ProjectViewModel(project: .empty(mode: .beforeAfter))
        let group = DiffGroup(
            id: "D1", status: .candidate,
            beforeRect: RectValue(x: 720, y: 880, width: 180, height: 40),
            afterRect: RectValue(x: 640, y: 880, width: 420, height: 60),
            diffPixels: 8432, classification: "changed", confidence: 0.62
        )

        let annotation = try XCTUnwrap(vm.acceptDiffGroup(group))

        XCTAssertEqual(vm.project.annotations.count, 1)
        XCTAssertEqual(annotation.id, "A1")
        XCTAssertEqual(annotation.mode, .beforeAfter)
        XCTAssertEqual(annotation.status, .candidate)
        XCTAssertEqual(annotation.beforeRect, group.beforeRect)
        XCTAssertEqual(annotation.afterRect, group.afterRect)
        XCTAssertEqual(vm.selectedAnnotationID, "A1")
    }

    // MARK: - AC13

    @MainActor
    func testAC13_ViewModelDetectDiffsPopulatesGroups() async throws {
        let beforeURL = try writePNG(makeImage(width: 800, height: 600, base: baseBlue), name: "before")
        let afterURL  = try writePNG(makeImage(width: 800, height: 600, base: baseBlue,
                                               rect: (200, 150, 120, 80)), name: "after")
        let vm = ProjectViewModel(project: .empty(mode: .beforeAfter))
        try await vm.loadImage(at: beforeURL, as: .before)
        try await vm.loadImage(at: afterURL, as: .after)

        try await vm.detectDiffs(options: .default)

        XCTAssertGreaterThanOrEqual(vm.project.diffGroups.count, 1)
    }

    // MARK: - AC14

    // MARK: - AC11b: 1 枚ずつ読み込んでも before/after が両方埋まる

    @MainActor
    func testAC11b_LoadImagesOneAtATimeFillsBothSlots() async throws {
        let firstURL  = try writePNG(makeImage(width: 320, height: 240, base: baseBlue), name: "first")
        let secondURL = try writePNG(makeImage(width: 320, height: 240, base: baseBlue,
                                               rect: (10, 10, 40, 40)), name: "second")
        let vm = ProjectViewModel(project: .empty(mode: .beforeAfter))

        // 1 枚目 → before スロット
        try await vm.importImageIntoNextBeforeAfterSlot(at: firstURL)
        XCTAssertNotNil(vm.image(for: .before))
        XCTAssertNil(vm.image(for: .after), "after must remain empty after first single import")

        // 2 枚目 → after スロット（before を上書きしない）
        try await vm.importImageIntoNextBeforeAfterSlot(at: secondURL)
        XCTAssertNotNil(vm.image(for: .before))
        XCTAssertNotNil(vm.image(for: .after), "second single import must fill the after slot")
        XCTAssertEqual(vm.project.images.filter { $0.role == .before }.count, 1)
        XCTAssertEqual(vm.project.images.filter { $0.role == .after }.count, 1)
    }

    func testAC14_RenderPixelDiffTemplate() async throws {
        let beforeURL = try writePNG(makeImage(width: 800, height: 600, base: baseBlue), name: "before")
        let afterURL  = try writePNG(makeImage(width: 800, height: 600, base: baseBlue,
                                               rect: (100, 100, 200, 120)), name: "after")
        var project = ProjectDocument.empty(mode: .beforeAfter)
        project.images = [
            ImageAsset(id: "before", role: .before, path: beforeURL.path,
                       width: 800, height: 600, scale: 1, alignmentOffset: nil),
            ImageAsset(id: "after", role: .after, path: afterURL.path,
                       width: 800, height: 600, scale: 1, alignmentOffset: nil)
        ]
        var config = ExportConfig.default
        config.template = .pixelDiff
        config.outputWidth = 1600

        let image = try await ExportRenderer().renderImage(project: project, config: config)
        XCTAssertEqual(image.width, 1600)
        XCTAssertGreaterThan(image.height, 0)
    }

    // MARK: - Per-candidate accept / ignore

    @MainActor
    func testIgnoreDiffGroupSetsStatusIgnored() throws {
        let vm = ProjectViewModel(project: .empty(mode: .beforeAfter))
        let group = DiffGroup(
            id: "D1", status: .candidate,
            beforeRect: RectValue(x: 0, y: 0, width: 10, height: 10),
            afterRect: RectValue(x: 0, y: 0, width: 10, height: 10),
            diffPixels: 100, classification: "changed", confidence: 0.5
        )
        vm.project.diffGroups = [group]

        vm.ignoreDiffGroup(group)

        XCTAssertEqual(vm.project.diffGroups.first?.status, .ignored)
        XCTAssertTrue(vm.project.annotations.isEmpty)
    }

    @MainActor
    func testAcceptDiffGroupCreatesAnnotationAndDropsCandidate() throws {
        let vm = ProjectViewModel(project: .empty(mode: .beforeAfter))
        let group = DiffGroup(
            id: "D1", status: .candidate,
            beforeRect: RectValue(x: 0, y: 0, width: 10, height: 10),
            afterRect: RectValue(x: 0, y: 0, width: 10, height: 10),
            diffPixels: 100, classification: "changed", confidence: 0.5
        )
        vm.project.diffGroups = [group]

        let annotation = try XCTUnwrap(vm.acceptDiffGroup(group))

        XCTAssertEqual(vm.project.annotations.count, 1)
        XCTAssertEqual(annotation.status, .candidate)
        // 元の候補は候補集合から外れる（黄色ハイライトと二重表示されない）。
        XCTAssertNotEqual(vm.project.diffGroups.first?.status, .candidate)
        XCTAssertTrue(vm.project.diffGroups.filter { $0.status == .candidate }.isEmpty)
    }

    // MARK: - Finer default granularity

    func testFinerDefaultMergeDistanceSeparatesTwoRegions() async throws {
        let w = 800, h = 600
        let before = makeImage(width: w, height: h, base: baseBlue)
        // 2 つの十分に離れた変更領域（x 方向に大きく分離）を別々に塗る。
        var after = makeImage(width: w, height: h, base: baseBlue, rect: (50, 100, 80, 80))
        after = compose(base: after, overlay: makeImage(width: w, height: h, base: baseBlue,
                                                         rect: (600, 100, 80, 80)),
                        rect: (600, 100, 80, 80))

        let groups = try await DiffEngine().detectDiffs(before: before, after: after, options: .default)
        XCTAssertGreaterThanOrEqual(groups.count, 2, "well-separated changes must stay as distinct candidates")
    }

    // MARK: - Grid segmentation: thin-bridge separation

    /// 2 つの離れた solid ブロックを 1px 幅の変更ラインで橋渡ししても、
    /// グリッドセグメンテーションは橋を無視して ≥2 グループに分離する
    /// （旧 flood-fill は 1 つの巨大グループに崩壊していた）。
    func testThinBridgeDoesNotCollapseIntoOneGiantBox() async throws {
        let w = 800, h = 600
        let before = makeImage(width: w, height: h, base: baseBlue)
        // 左右 2 ブロック + それらを繋ぐ 1px 幅の水平ライン。
        var after = makeImage(width: w, height: h, base: baseBlue, rect: (60, 280, 80, 80))
        after = compose(base: after,
                        overlay: makeImage(width: w, height: h, base: baseBlue, rect: (660, 280, 80, 80)),
                        rect: (660, 280, 80, 80))
        after = compose(base: after,
                        overlay: makeImage(width: w, height: h, base: baseBlue, rect: (140, 319, 520, 1)),
                        rect: (140, 319, 520, 1))

        let groups = try await DiffEngine().detectDiffs(before: before, after: after, options: .default)

        XCTAssertGreaterThanOrEqual(groups.count, 2, "thin 1px bridge must not connect the two blocks")
        let fullArea = Double(w * h)
        for g in groups {
            guard let r = g.afterRect ?? g.beforeRect else { return XCTFail("group has no rect") }
            XCTAssertLessThan(Double(r.width * r.height), fullArea * 0.5,
                              "no group may span the whole image")
        }
    }

    // MARK: - Grid segmentation: isolated noise robustness

    /// 散在する孤立 1px 変更ピクセルはセル被覆率を満たさず、グループを生成しない。
    func testScatteredSinglePixelNoiseProducesNoGroups() async throws {
        let w = 400, h = 300
        let before = makeImage(width: w, height: h, base: baseBlue)
        var after = makeImage(width: w, height: h, base: baseBlue)
        // 24px 間隔で 1px の赤点を散布（各セルに 1px 以下 → 被覆率不足）。
        for y in stride(from: 10, to: h - 10, by: 24) {
            for x in stride(from: 10, to: w - 10, by: 24) {
                after = compose(base: after,
                                overlay: makeImage(width: w, height: h, base: baseBlue, rect: (x, y, 1, 1)),
                                rect: (x, y, 1, 1))
            }
        }

        let groups = try await DiffEngine().detectDiffs(before: before, after: after, options: .default)
        XCTAssertEqual(groups.count, 0, "isolated single-pixel noise must not create diff groups")
    }

    // MARK: - detectDiffs honors passed-in options

    @MainActor
    func testDetectDiffsHonorsPassedOptions() async throws {
        let beforeURL = try writePNG(makeImage(width: 400, height: 300, base: baseBlue), name: "before")
        // 全画素 +10。colorThreshold=24（default）では無視されるが、5 では検出される。
        let afterURL = try writePNG(makeImage(width: 400, height: 300, base: baseBlue, uniformDelta: 10), name: "after")
        let vm = ProjectViewModel(project: .empty(mode: .beforeAfter))
        try await vm.loadImage(at: beforeURL, as: .before)
        try await vm.loadImage(at: afterURL, as: .after)

        var sensitive = DiffOptions.default
        sensitive.colorThreshold = 5
        try await vm.detectDiffs(options: sensitive)
        XCTAssertGreaterThanOrEqual(vm.project.diffGroups.count, 1, "low colorThreshold must detect the +10 shift")

        try await vm.detectDiffs(options: .default)
        XCTAssertEqual(vm.project.diffGroups.count, 0, "default colorThreshold must ignore the +10 shift")
    }

    // MARK: - Density: diffuse glow dropped, crisp solid block kept

    /// (a) 広い領域に疎な市松模様で「やや上回る」変更を撒く（低密度の拡散変更 = グロー相当）と、
    /// (b) 小さな solid ブロックを完全変更する。
    /// density フィルタは拡散領域を落とし（or 巨大な低密度ボックスを作らせず）、
    /// solid ブロックは検出する。
    func testDiffuseSparseDroppedButCrispSolidKept() async throws {
        let w = 800, h = 600
        let red: (UInt8, UInt8, UInt8) = (255, 0, 0)
        let before = makeImage(width: w, height: h, base: baseBlue)
        // (a) 上部の広い領域 (x:40..560, y:40..360) に 3px 格子で疎な 1px 赤点（拡散グロー相当）。
        //     各 8×8 セルの被覆率は ~14% で minimumCellCoverage(0.35) 未満 → 低密度でセルが起きない。
        // (b) 小さな solid ブロック (600..690, 420..490) は完全変更・高密度。
        let solid = (x: 600, y: 420, w: 90, h: 70)
        let after = makeImage(width: w, height: h, base: baseBlue) { x, y in
            if x >= solid.x, x < solid.x + solid.w, y >= solid.y, y < solid.y + solid.h { return red }
            if x >= 40, x < 560, y >= 40, y < 360, x % 3 == 0, y % 3 == 0 { return red }
            return nil
        }

        let groups = try await DiffEngine().detectDiffs(before: before, after: after, options: .default)

        // solid ブロックは検出される（bbox が solid 矩形と重なる候補が存在する）。
        let sx0 = CGFloat(solid.x), sx1 = CGFloat(solid.x + solid.w)
        let sy0 = CGFloat(solid.y), sy1 = CGFloat(solid.y + solid.h)
        let detectedSolid = groups.contains { g in
            guard let r = g.afterRect ?? g.beforeRect else { return false }
            return r.x <= sx1 && r.x + r.width >= sx0 &&
                   r.y <= sy1 && r.y + r.height >= sy0
        }
        XCTAssertTrue(detectedSolid, "crisp solid block must be detected")

        // 拡散領域は巨大な低密度ボックスを作らない。
        let fullArea = Double(w * h)
        for g in groups {
            guard let r = g.afterRect ?? g.beforeRect else { return XCTFail("group has no rect") }
            XCTAssertLessThan(Double(r.width * r.height), fullArea * 0.3,
                              "diffuse sparse region must not yield a dominating low-density box")
            XCTAssertGreaterThanOrEqual(g.confidence, DiffOptions.default.minimumDensity,
                                        "surviving groups must meet the density floor")
        }
    }

    // MARK: - Density: multiple discrete solid blocks stay separate

    /// よく離れた 3 つの solid ブロック → 3 領域以上に分離し、どれも全画像を覆わない。
    func testThreeDiscreteSolidBlocksStaySeparate() async throws {
        let w = 900, h = 300
        let before = makeImage(width: w, height: h, base: baseBlue)
        var after = makeImage(width: w, height: h, base: baseBlue, rect: (50, 110, 80, 80))
        for bx in [400, 760] {
            let r = (x: bx, y: 110, w: 80, h: 80)
            after = compose(base: after,
                            overlay: makeImage(width: w, height: h, base: baseBlue, rect: r),
                            rect: r)
        }

        let groups = try await DiffEngine().detectDiffs(before: before, after: after, options: .default)

        XCTAssertGreaterThanOrEqual(groups.count, 3, "three separated solid blocks must yield ≥3 regions")
        let fullArea = Double(w * h)
        for g in groups {
            guard let r = g.afterRect ?? g.beforeRect else { return XCTFail("group has no rect") }
            XCTAssertLessThan(Double(r.width * r.height), fullArea * 0.4,
                              "no region may span the whole image")
        }
    }

    /// base 色の上に `paint(x, y)` が非 nil を返した画素だけを塗った画像を 1 パスで生成する。
    /// 大量の散点を compose 連鎖で作るとフルイメージ再描画が積み重なりクラッシュ/タイムアウトするため、
    /// 単一バッファに直接書き込む。
    private func makeImage(width: Int, height: Int,
                          base: (UInt8, UInt8, UInt8),
                          paint: (Int, Int) -> (UInt8, UInt8, UInt8)?) -> CGImage {
        let bpp = 4, bytesPerRow = width * bpp
        var buf = [UInt8](repeating: 0, count: height * bytesPerRow)
        for y in 0..<height {
            for x in 0..<width {
                let i = y * bytesPerRow + x * bpp
                let c = paint(x, y) ?? base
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

    /// 2 つの矩形を 1 枚に重ねる（行優先 RGBA をコピー）。
    private func compose(base: CGImage, overlay: CGImage, rect: (x: Int, y: Int, w: Int, h: Int)) -> CGImage {
        let width = base.width, height = base.height
        let bpp = 4, bytesPerRow = width * bpp
        let cs = CGColorSpace(name: CGColorSpace.sRGB)!
        var baseBuf = [UInt8](repeating: 0, count: height * bytesPerRow)
        var ovBuf = [UInt8](repeating: 0, count: height * bytesPerRow)
        baseBuf.withUnsafeMutableBytes { ptr in
            let ctx = CGContext(data: ptr.baseAddress, width: width, height: height, bitsPerComponent: 8,
                                bytesPerRow: bytesPerRow, space: cs,
                                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
            ctx.draw(base, in: CGRect(x: 0, y: 0, width: width, height: height))
        }
        ovBuf.withUnsafeMutableBytes { ptr in
            let ctx = CGContext(data: ptr.baseAddress, width: width, height: height, bitsPerComponent: 8,
                                bytesPerRow: bytesPerRow, space: cs,
                                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
            ctx.draw(overlay, in: CGRect(x: 0, y: 0, width: width, height: height))
        }
        for y in rect.y..<(rect.y + rect.h) {
            for x in rect.x..<(rect.x + rect.w) {
                let i = y * bytesPerRow + x * bpp
                baseBuf[i] = ovBuf[i]; baseBuf[i + 1] = ovBuf[i + 1]
                baseBuf[i + 2] = ovBuf[i + 2]; baseBuf[i + 3] = ovBuf[i + 3]
            }
        }
        return baseBuf.withUnsafeMutableBytes { ptr -> CGImage in
            CGContext(data: ptr.baseAddress, width: width, height: height, bitsPerComponent: 8,
                      bytesPerRow: bytesPerRow, space: cs,
                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!.makeImage()!
        }
    }
}
