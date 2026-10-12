import XCTest
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers
@testable import PatchLens

/// `patchlens verify` の stdout コントラクトを end-to-end で固定する golden fixture テスト
/// （docs/spec/15「ヘッドレス verify コントラクト」§P4）。
///
/// 各シナリオは実 `.patchlens` パッケージ（project.json + images/）と検証用スクリーンショットを
/// **決定的に**その場で生成し、GUI と同じ共有パイプライン（`HeadlessVerifyCLI.run` →
/// `ConformancePassRunner` → `AlignmentEstimator` / `ConformanceEngine`）へ通す。得られた契約 JSON を
/// `Fixtures/VerifyGoldenFixtures/*.json` に固定した golden と比較する。
///
/// **PNG は一切コミットしない。** `AlignmentEstimator`/`ConformanceEngine` は PNG のバイト列ではなく
/// デコード後のピクセル値だけを見るため、同一の決定的生成コード（乱数・フォント描画・外部依存なし、
/// 生バッファへの矩形塗りのみ）を実行すれば、PNG エンコーダの違いに関わらずどの macOS でも同一の
/// 判定結果になる。テストコード自体が「画像の仕様書」を兼ねるため、バイナリを固定するより
/// このリポジトリで確認可能で、レビュー可能で、軽量。
///
/// 再生成: `make verify-fixtures`（`PatchLensTests/Fixtures/VerifyGoldenFixtures/*.json` を更新し、
/// 手動 CLI 検証用の実パッケージを git 管理外の `fixtures/verify/` に書き出す）。
final class VerifyGoldenFixtureTests: XCTestCase {

    // MARK: - Shared canvas geometry (documented in Fixtures/VerifyGoldenFixtures/README.md)

    private static let canvasWidth = 128
    private static let canvasHeight = 96
    private static let background: (UInt8, UInt8, UInt8) = (235, 235, 235)

    /// アライメント確信度を稼ぐための構造化ランドマーク（左半分, x < 60）。重ならない 6 ブロック。
    private static let landmarks: [(rect: (x: Int, y: Int, w: Int, h: Int), color: (UInt8, UInt8, UInt8))] = [
        ((4, 4, 24, 20), (30, 60, 180)),
        ((32, 8, 20, 28), (200, 140, 20)),
        ((4, 36, 28, 16), (20, 150, 90)),
        ((36, 44, 20, 24), (180, 30, 120)),
        ((4, 60, 24, 20), (90, 90, 200)),
        ((32, 72, 22, 20), (210, 90, 40))
    ]

    /// 注釈用の「プレイグラウンド」（右半分, x >= 68）。ランドマークと重ならない。
    private static let slotA = (x: 68, y: 4, w: 40, h: 24)
    private static let slotB = (x: 68, y: 34, w: 40, h: 24)
    private static let slotC = (x: 68, y: 64, w: 40, h: 24)

    private static let brandBlue: (UInt8, UInt8, UInt8) = (37, 99, 235)
    private static let warnAmber: (UInt8, UInt8, UInt8) = (217, 119, 6)
    private static let addGreen: (UInt8, UInt8, UInt8) = (5, 150, 105)

    private static func rect(_ r: (x: Int, y: Int, w: Int, h: Int)) -> RectValue {
        RectValue(x: CGFloat(r.x), y: CGFloat(r.y), width: CGFloat(r.w), height: CGFloat(r.h))
    }

    // MARK: - Deterministic pixel rendering (no AA, no fonts, no randomness)

    /// `background` を敷いた上に `blocks` を塗り重ねた RGBA8 画像を生成する。矩形は軸整列の
    /// 生バッファ書き込みのみで、CoreGraphics のベクタ描画・アンチエイリアシングを経由しない
    /// （どの macOS / GPU でもピクセル値がビット単位で同一になることを保証する）。
    private func renderImage(
        width: Int, height: Int,
        blocks: [(rect: (x: Int, y: Int, w: Int, h: Int), color: (UInt8, UInt8, UInt8))]
    ) -> CGImage {
        let bpp = 4, bytesPerRow = width * bpp
        var buf = [UInt8](repeating: 0, count: height * bytesPerRow)
        for y in 0..<height {
            for x in 0..<width {
                let i = y * bytesPerRow + x * bpp
                var c = Self.background
                for block in blocks
                where x >= block.rect.x && x < block.rect.x + block.rect.w
                    && y >= block.rect.y && y < block.rect.y + block.rect.h {
                    c = block.color
                }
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

    private func writePNG(_ image: CGImage, to url: URL) throws {
        let dest = try XCTUnwrap(CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(dest, image, nil)
        XCTAssertTrue(CGImageDestinationFinalize(dest))
    }

    private func tempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("patchlens-verify-golden-fixtures")
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    // MARK: - Fixture catalogue

    /// 1 シナリオ = 実パッケージを組み立てる `project` + 検証用 `screenshot`。
    private struct BuiltFixture {
        var project: ProjectDocument
        var screenshot: CGImage
    }

    /// golden ファイル名（拡張子なし）と対応する終了コード。README と一致させること。
    private enum Fixture: String, CaseIterable {
        case singleAllSatisfied = "single-all-satisfied"
        case singleOneViolated = "single-one-violated"
        case singleUnclearLowConfidence = "single-unclear-low-confidence"
        case beforeAfterMixed = "before-after-mixed"
        case beforeAfterRemoveAnnotation = "before-after-remove-annotation"

        var expectedExitCode: VerifyContract.ExitCode {
            switch self {
            case .singleAllSatisfied: return .pass
            case .singleOneViolated: return .violated
            case .singleUnclearLowConfidence: return .inconclusive
            case .beforeAfterMixed: return .violated
            case .beforeAfterRemoveAnnotation: return .pass
            }
        }
    }

    /// scratch（一時ソース PNG 置き場）から `BuiltFixture` を組み立てる。
    private func build(_ fixture: Fixture, scratch: URL) throws -> BuiltFixture {
        switch fixture {
        case .singleAllSatisfied: return try buildSingleAllSatisfied(scratch: scratch)
        case .singleOneViolated: return try buildSingleOneViolated(scratch: scratch)
        case .singleUnclearLowConfidence: return try buildSingleUnclearLowConfidence(scratch: scratch)
        case .beforeAfterMixed: return try buildBeforeAfterMixed(scratch: scratch)
        case .beforeAfterRemoveAnnotation: return try buildBeforeAfterRemoveAnnotation(scratch: scratch)
        }
    }

    // MARK: - Fixture 1: single mode, all confirmed annotations satisfied → exit 0

    private func buildSingleAllSatisfied(scratch: URL) throws -> BuiltFixture {
        let baseline = renderImage(width: Self.canvasWidth, height: Self.canvasHeight, blocks: Self.landmarks)
        let baselineURL = scratch.appendingPathComponent("source.png")
        try writePNG(baseline, to: baselineURL)

        let source = ImageAsset(id: "source", role: .source, path: baselineURL.path,
                                width: Self.canvasWidth, height: Self.canvasHeight, scale: 1, alignmentOffset: nil)

        let a1 = Annotation(
            id: "A1", type: .style, mode: .single,
            targetRect: Self.rect(Self.slotA), beforeRect: nil, afterRect: nil, callout: nil,
            instruction: "Recolor the primary call-to-action block to brand blue.",
            before: nil, after: nil, priority: .high, classification: nil,
            doNotChange: false, tags: ["style", "cta"], status: .confirmed)
        let a2 = Annotation(
            id: "A2", type: .constraint, mode: .single,
            targetRect: Self.rect(Self.slotB), beforeRect: nil, afterRect: nil, callout: nil,
            instruction: "Do not modify the logo block.",
            before: nil, after: nil, priority: .high, classification: nil,
            doNotChange: true, tags: ["constraint", "brand"], status: .confirmed,
            constraintReason: .brandLock)

        var project = ProjectDocument.empty(mode: .single)
        project.title = "Verify golden fixture: single-all-satisfied"
        project.images = [source]
        project.annotations = [a1, a2]

        // A1 は実際に変更（slotA を brand blue へ）、A2 は不変のまま。
        let screenshot = renderImage(
            width: Self.canvasWidth, height: Self.canvasHeight,
            blocks: Self.landmarks + [(rect: Self.slotA, color: Self.brandBlue)]
        )
        return BuiltFixture(project: project, screenshot: screenshot)
    }

    // MARK: - Fixture 2: single mode, one violated among satisfied → exit 1

    private func buildSingleOneViolated(scratch: URL) throws -> BuiltFixture {
        let baseline = renderImage(width: Self.canvasWidth, height: Self.canvasHeight, blocks: Self.landmarks)
        let baselineURL = scratch.appendingPathComponent("source.png")
        try writePNG(baseline, to: baselineURL)

        let source = ImageAsset(id: "source", role: .source, path: baselineURL.path,
                                width: Self.canvasWidth, height: Self.canvasHeight, scale: 1, alignmentOffset: nil)

        let a1 = Annotation(
            id: "A1", type: .style, mode: .single,
            targetRect: Self.rect(Self.slotA), beforeRect: nil, afterRect: nil, callout: nil,
            instruction: "Recolor the primary call-to-action block to brand blue.",
            before: nil, after: nil, priority: .high, classification: nil,
            doNotChange: false, tags: ["style", "cta"], status: .confirmed)
        let a2 = Annotation(
            id: "A2", type: .style, mode: .single,
            targetRect: Self.rect(Self.slotB), beforeRect: nil, afterRect: nil, callout: nil,
            instruction: "Increase the helper text contrast to warning amber.",
            before: nil, after: nil, priority: .medium, classification: nil,
            doNotChange: false, tags: ["style", "contrast"], status: .confirmed)
        let a3 = Annotation(
            id: "A3", type: .constraint, mode: .single,
            targetRect: Self.rect(Self.slotC), beforeRect: nil, afterRect: nil, callout: nil,
            instruction: "Do not alter the legal footer text.",
            before: nil, after: nil, priority: .high, classification: nil,
            doNotChange: true, tags: ["constraint", "legal"], status: .confirmed,
            constraintReason: .legalLock)

        var project = ProjectDocument.empty(mode: .single)
        project.title = "Verify golden fixture: single-one-violated"
        project.images = [source]
        project.annotations = [a1, a2, a3]

        // A1 は変更済み（satisfied）。A2 は未変更のまま = change 注釈の違反（violated）。
        // A3（constraint）も未変更のまま = satisfied。
        let screenshot = renderImage(
            width: Self.canvasWidth, height: Self.canvasHeight,
            blocks: Self.landmarks + [(rect: Self.slotA, color: Self.brandBlue)]
        )
        return BuiltFixture(project: project, screenshot: screenshot)
    }

    // MARK: - Fixture 3: low alignment confidence → every verdict unclear → exit 2

    /// baseline/verify を完全な単色（構造ゼロ）にする。`AlignmentEstimator` の NCC は分散ゼロの
    /// 画素対で相関を定義できず（`ConformanceEngine`/`AlignmentEstimator` の `denom > 1e-6` ガード）、
    /// confidence は厳密に 0 になる（`minimumConfidence = 0.55` を必ず下回る）。オフセット/スケールの
    /// 探索結果に関わらず confidence ゲート（ガードレール 1）が先に効くため、どのアノテーションも
    /// 例外なく `.unclear` に倒れる — resample や曖昧帯の判定より前段の、最も決定的な unclear 経路。
    private func buildSingleUnclearLowConfidence(scratch: URL) throws -> BuiltFixture {
        let flat = renderImage(width: Self.canvasWidth, height: Self.canvasHeight, blocks: [])
        let baselineURL = scratch.appendingPathComponent("source.png")
        try writePNG(flat, to: baselineURL)

        let source = ImageAsset(id: "source", role: .source, path: baselineURL.path,
                                width: Self.canvasWidth, height: Self.canvasHeight, scale: 1, alignmentOffset: nil)

        let a1 = Annotation(
            id: "A1", type: .style, mode: .single,
            targetRect: Self.rect(Self.slotA), beforeRect: nil, afterRect: nil, callout: nil,
            instruction: "Recolor the primary call-to-action block to brand blue.",
            before: nil, after: nil, priority: .high, classification: nil,
            doNotChange: false, tags: ["style"], status: .confirmed)
        let a2 = Annotation(
            id: "A2", type: .constraint, mode: .single,
            targetRect: Self.rect(Self.slotB), beforeRect: nil, afterRect: nil, callout: nil,
            instruction: "Do not modify the logo block.",
            before: nil, after: nil, priority: .high, classification: nil,
            doNotChange: true, tags: ["constraint"], status: .confirmed,
            constraintReason: .brandLock)

        var project = ProjectDocument.empty(mode: .single)
        project.title = "Verify golden fixture: single-unclear-low-confidence"
        project.images = [source]
        project.annotations = [a1, a2]

        // screenshot も同じ単色（内容は無関係 — confidence ゲートが変化比率評価より先に効く）。
        let screenshot = renderImage(width: Self.canvasWidth, height: Self.canvasHeight, blocks: [])
        return BuiltFixture(project: project, screenshot: screenshot)
    }

    // MARK: - Fixture 4: beforeAfter mode, two target mismatches and one satisfied constraint → exit 1

    private func buildBeforeAfterMixed(scratch: URL) throws -> BuiltFixture {
        let afterImage = renderImage(width: Self.canvasWidth, height: Self.canvasHeight, blocks: Self.landmarks)
        let beforeImage = renderImage(width: Self.canvasWidth, height: Self.canvasHeight, blocks: Self.landmarks)
        let afterURL = scratch.appendingPathComponent("after.png")
        let beforeURL = scratch.appendingPathComponent("before.png")
        try writePNG(afterImage, to: afterURL)
        try writePNG(beforeImage, to: beforeURL)

        let before = ImageAsset(id: "before", role: .before, path: beforeURL.path,
                                width: Self.canvasWidth, height: Self.canvasHeight, scale: 1, alignmentOffset: nil)
        let after = ImageAsset(id: "after", role: .after, path: afterURL.path,
                               width: Self.canvasWidth, height: Self.canvasHeight, scale: 1, alignmentOffset: nil)

        let a1 = Annotation(
            id: "A1", type: .style, mode: .beforeAfter,
            targetRect: nil, beforeRect: Self.rect(Self.slotA), afterRect: Self.rect(Self.slotA), callout: nil,
            instruction: "Match the primary call-to-action block to the after image.",
            before: nil, after: nil, priority: .high, classification: "changed",
            doNotChange: false, tags: ["style"], status: .confirmed)
        let a2 = Annotation(
            id: "A2", type: .constraint, mode: .beforeAfter,
            targetRect: nil, beforeRect: Self.rect(Self.slotB), afterRect: Self.rect(Self.slotB), callout: nil,
            instruction: "Do not reorder the left navigation.",
            before: nil, after: nil, priority: .high, classification: nil,
            doNotChange: true, tags: ["constraint", "nav"], status: .confirmed,
            constraintReason: .layoutLock)
        let a3 = Annotation(
            id: "A3", type: .add, mode: .beforeAfter,
            targetRect: nil, beforeRect: nil, afterRect: Self.rect(Self.slotC), callout: nil,
            instruction: "Match the quick-actions region to the after image.",
            before: nil, after: nil, priority: .medium, classification: "added",
            doNotChange: false, tags: ["add", "card"], status: .confirmed)

        var project = ProjectDocument.empty(mode: .beforeAfter)
        project.title = "Verify golden fixture: before-after-mixed"
        project.images = [before, after]
        project.annotations = [a1, a2, a3]

        // slotA / slotC は期待 after と不一致（violated）、slotB は一致（satisfied）。
        let screenshot = renderImage(
            width: Self.canvasWidth, height: Self.canvasHeight,
            blocks: Self.landmarks + [
                (rect: Self.slotA, color: Self.brandBlue),
                (rect: Self.slotC, color: Self.addGreen)
            ]
        )
        return BuiltFixture(project: project, screenshot: screenshot)
    }

    // MARK: - Fixture 5: beforeAfter mode, canonical remove annotation (beforeRect only) → exit 0

    /// `type=remove` の正準形（`afterRect`/`targetRect` が nil, `beforeRect` のみ）。
    /// `ConformanceEngine.region(for:)` の beforeRect フォールバックを経由する。screenshot は
    /// baseline(after) と一致（＝要素が除去された期待状態）させ、satisfied を固定する。
    private func buildBeforeAfterRemoveAnnotation(scratch: URL) throws -> BuiltFixture {
        let afterImage = renderImage(width: Self.canvasWidth, height: Self.canvasHeight, blocks: Self.landmarks)
        let beforeImage = renderImage(
            width: Self.canvasWidth, height: Self.canvasHeight,
            blocks: Self.landmarks + [(rect: Self.slotA, color: Self.brandBlue)]
        )
        let afterURL = scratch.appendingPathComponent("after.png")
        let beforeURL = scratch.appendingPathComponent("before.png")
        try writePNG(afterImage, to: afterURL)
        try writePNG(beforeImage, to: beforeURL)

        let before = ImageAsset(id: "before", role: .before, path: beforeURL.path,
                                width: Self.canvasWidth, height: Self.canvasHeight, scale: 1, alignmentOffset: nil)
        let after = ImageAsset(id: "after", role: .after, path: afterURL.path,
                               width: Self.canvasWidth, height: Self.canvasHeight, scale: 1, alignmentOffset: nil)

        let a1 = Annotation(
            id: "A1", type: .remove, mode: .beforeAfter,
            targetRect: nil, beforeRect: Self.rect(Self.slotA), afterRect: nil, callout: nil,
            instruction: "Remove the promotional banner; it no longer exists in the after image.",
            before: nil, after: nil, priority: .medium, classification: "removed",
            doNotChange: false, tags: ["remove"], status: .confirmed)

        var project = ProjectDocument.empty(mode: .beforeAfter)
        project.title = "Verify golden fixture: before-after-remove-annotation"
        project.images = [before, after]
        project.annotations = [a1]

        // screenshot は期待 after と同一。除去後の空いた領域が一致するため satisfied。
        let screenshot = renderImage(width: Self.canvasWidth, height: Self.canvasHeight, blocks: Self.landmarks)
        return BuiltFixture(project: project, screenshot: screenshot)
    }

    // MARK: - Package materialization (shared by comparison tests and the recorder)

    private func writePackage(_ built: BuiltFixture, root: URL) throws -> HeadlessVerifyOptions {
        let pkg = root.appendingPathComponent("project.patchlens", isDirectory: true)
        try ProjectStore().save(built.project, to: pkg)
        let screenshotURL = root.appendingPathComponent("screenshot.png")
        try writePNG(built.screenshot, to: screenshotURL)
        return HeadlessVerifyOptions(projectPath: pkg.path, screenshotPath: screenshotURL.path)
    }

    // MARK: - Golden comparison

    /// 浮動小数（alignment.scale/confidence/offset.{x,y}, changedPixelRatio, unclearRate）は
    /// 明示的な許容誤差で比較する。verdict / annotationID / source / contractVersion / 配列順序 /
    /// exit code は厳密一致で比較する（docs/spec/15 のコントラクトそのものなので丸めない）。
    private let floatTolerance = 0.02

    private func loadGolden(_ fixture: Fixture) throws -> VerifyContract.ResultPayload {
        let bundle = Bundle(for: Self.self)
        let url = try XCTUnwrap(
            bundle.url(forResource: fixture.rawValue, withExtension: "json"),
            """
            Required golden fixture '\(fixture.rawValue).json' not found in the test bundle. \
            Check the test target's resources or regenerate with `make verify-fixtures`.
            """
        )
        let data = try Data(contentsOf: url)
        return try JSONDecoder().decode(VerifyContract.ResultPayload.self, from: data)
    }

    private func assertMatchesGolden(_ fixture: Fixture) async throws {
        let scratch = try tempDir()
        let built = try build(fixture, scratch: scratch)
        let options = try writePackage(built, root: try tempDir())

        let actual = try await HeadlessVerifyCLI.run(options: options)
        let golden = try loadGolden(fixture)

        XCTAssertEqual(actual.contractVersion, golden.contractVersion, "\(fixture.rawValue): contractVersion")

        XCTAssertEqual(actual.alignment.scale, golden.alignment.scale, accuracy: floatTolerance,
                       "\(fixture.rawValue): alignment.scale")
        XCTAssertEqual(actual.alignment.confidence, golden.alignment.confidence, accuracy: floatTolerance,
                       "\(fixture.rawValue): alignment.confidence")
        XCTAssertEqual(actual.alignment.offset.x, golden.alignment.offset.x, accuracy: floatTolerance,
                       "\(fixture.rawValue): alignment.offset.x")
        XCTAssertEqual(actual.alignment.offset.y, golden.alignment.offset.y, accuracy: floatTolerance,
                       "\(fixture.rawValue): alignment.offset.y")

        XCTAssertEqual(actual.unclearRate, golden.unclearRate, accuracy: floatTolerance,
                       "\(fixture.rawValue): unclearRate")

        XCTAssertEqual(actual.verdicts.map(\.annotationID), golden.verdicts.map(\.annotationID),
                       "\(fixture.rawValue): verdict IDs/order must match exactly (ID-ascending contract)")
        XCTAssertEqual(actual.verdicts.map(\.verdict), golden.verdicts.map(\.verdict),
                       "\(fixture.rawValue): verdicts must match exactly")
        XCTAssertEqual(actual.verdicts.map(\.source), golden.verdicts.map(\.source),
                       "\(fixture.rawValue): verdict sources must match exactly")
        XCTAssertEqual(actual.verdicts.count, golden.verdicts.count)
        for (a, g) in zip(actual.verdicts, golden.verdicts) {
            XCTAssertEqual(a.changedPixelRatio, g.changedPixelRatio, accuracy: floatTolerance,
                           "\(fixture.rawValue): changedPixelRatio for \(a.annotationID)")
        }

        XCTAssertEqual(actual.summary, golden.summary, "\(fixture.rawValue): summary")

        XCTAssertEqual(VerifyContract.exitCode(for: actual.verdicts), fixture.expectedExitCode,
                       "\(fixture.rawValue): exit code")
        XCTAssertEqual(VerifyContract.exitCode(for: golden.verdicts), fixture.expectedExitCode,
                       "\(fixture.rawValue): golden file itself must encode the documented exit code")
    }

    // MARK: - Tests (one per fixture; the assertion is one call, kept 1:1 with the file for traceability)

    func testSingleAllSatisfied_MatchesGolden() async throws {
        try await assertMatchesGolden(.singleAllSatisfied)
    }

    func testSingleOneViolated_MatchesGolden() async throws {
        try await assertMatchesGolden(.singleOneViolated)
    }

    func testSingleUnclearLowConfidence_MatchesGolden() async throws {
        try await assertMatchesGolden(.singleUnclearLowConfidence)
    }

    func testBeforeAfterMixed_MatchesGolden() async throws {
        try await assertMatchesGolden(.beforeAfterMixed)
    }

    func testBeforeAfterRemoveAnnotation_MatchesGolden() async throws {
        try await assertMatchesGolden(.beforeAfterRemoveAnnotation)
    }

    // MARK: - Recorder (regenerates golden JSON + runnable reference packages; gated, opt-in)

    /// `PATCHLENS_VERIFY_FIXTURE_OUT` が設定されているときだけ動く（`make verify-fixtures`）。
    /// 通常の `make test` では skip され、golden の意図しない上書きを防ぐ。
    ///
    /// App Sandbox 下のテストホストは任意パスへ直接書けない（`SampleProjectGeneratorTests` と同じ制約）
    /// ため、サンドボックスコンテナ内 Caches のステージングへ書き出し、サンドボックス外で動く
    /// `make verify-fixtures` が `PatchLensTests/Fixtures/VerifyGoldenFixtures/`（golden JSON, git 管理）
    /// と `fixtures/verify/`（実パッケージ, git 管理外・手動 CLI 検証用）へ振り分けてコピーする。
    func testRecordGoldenFixtures() async throws {
        guard let raw = ProcessInfo.processInfo.environment["PATCHLENS_VERIFY_FIXTURE_OUT"],
              !raw.trimmingCharacters(in: .whitespaces).isEmpty else {
            throw XCTSkip("Set PATCHLENS_VERIFY_FIXTURE_OUT to regenerate golden fixtures (e.g. `make verify-fixtures`).")
        }
        let caches = try FileManager.default.url(
            for: .cachesDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
        let staging = caches.appendingPathComponent("patchlens-verify-fixtures", isDirectory: true)
        let goldenOut = staging.appendingPathComponent("golden", isDirectory: true)
        let packagesOut = staging.appendingPathComponent("packages", isDirectory: true)
        try FileManager.default.createDirectory(at: goldenOut, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: packagesOut, withIntermediateDirectories: true)
        print("PATCHLENS_VERIFY_FIXTURE_STAGING=\(staging.path)")

        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]

        for fixture in Fixture.allCases {
            let scratch = try tempDir()
            let built = try build(fixture, scratch: scratch)

            let pkgRoot = packagesOut.appendingPathComponent(fixture.rawValue, isDirectory: true)
            if FileManager.default.fileExists(atPath: pkgRoot.path) {
                try FileManager.default.removeItem(at: pkgRoot)
            }
            try FileManager.default.createDirectory(at: pkgRoot, withIntermediateDirectories: true)
            let options = try writePackage(built, root: pkgRoot)

            let result = try await HeadlessVerifyCLI.run(options: options)
            XCTAssertEqual(VerifyContract.exitCode(for: result.verdicts), fixture.expectedExitCode,
                           "\(fixture.rawValue): recorded result must match the documented exit code before it becomes golden")

            let data = try encoder.encode(result)
            try data.write(to: goldenOut.appendingPathComponent("\(fixture.rawValue).json"), options: .atomic)
        }
    }
}
