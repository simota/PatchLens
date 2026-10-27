import XCTest
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers
@testable import PatchLens

/// `patchlens verify` の CLI 固有オーケストレーション（`HeadlessVerifyCLI`）の単体テスト。
/// 引数解釈は純粋関数として、project/画像解決とエンドツーエンド実行は実際の `.patchlens`
/// パッケージ（`ProjectStore` 経由）を使って検証する。採点コアそのものの正しさは
/// `ConformanceEngineTests` / `ConformanceGuardrailTests` の責務なので、ここでは
/// 「CLI 入力 → ProjectDocument/CGImage の解決 → 共有パイプライン呼び出し → 契約 JSON」の
/// 配線が正しいことに焦点を当てる。
final class HeadlessVerifyCLITests: XCTestCase {

    func testParseArguments_EmptyOrFlagValuesAreRejected() {
        let malformedArguments = [
            ["--project", "", "--screenshot", "/a/s.png"],
            ["--project", "/a/p.patchlens", "--screenshot", ""],
            ["--project", "--screenshot", "--screenshot", "/a/s.png"],
            ["--project", "/a/p.patchlens", "--screenshot", "--bogus"]
        ]
        for arguments in malformedArguments {
            guard case .failure(.invalidArguments) = HeadlessVerifyCLI.parseArguments(arguments) else {
                XCTFail("expected invalid arguments: \(arguments)")
                continue
            }
        }
    }

    // MARK: - Argument parsing (pure)

    func testParseArguments_Valid_ProjectThenScreenshot() {
        let result = HeadlessVerifyCLI.parseArguments(["--project", "/a/p.patchlens", "--screenshot", "/a/s.png"])
        switch result {
        case .success(let options):
            XCTAssertEqual(options.projectPath, "/a/p.patchlens")
            XCTAssertEqual(options.screenshotPath, "/a/s.png")
        case .failure(let error):
            XCTFail("expected success, got \(error)")
        }
    }

    func testParseArguments_Valid_ScreenshotThenProject_OrderIndependent() {
        let result = HeadlessVerifyCLI.parseArguments(["--screenshot", "/a/s.png", "--project", "/a/p.patchlens"])
        switch result {
        case .success(let options):
            XCTAssertEqual(options.projectPath, "/a/p.patchlens")
            XCTAssertEqual(options.screenshotPath, "/a/s.png")
        case .failure(let error):
            XCTFail("expected success, got \(error)")
        }
    }

    func testParseArguments_MissingProject_Fails() {
        let result = HeadlessVerifyCLI.parseArguments(["--screenshot", "/a/s.png"])
        XCTAssertEqual(result, .failure(.invalidArguments("missing required --project <path.patchlens>")))
    }

    func testParseArguments_MissingScreenshot_Fails() {
        let result = HeadlessVerifyCLI.parseArguments(["--project", "/a/p.patchlens"])
        XCTAssertEqual(result, .failure(.invalidArguments("missing required --screenshot <after.png>")))
    }

    func testParseArguments_UnknownFlag_Fails() {
        let result = HeadlessVerifyCLI.parseArguments(["--project", "/a/p.patchlens", "--screenshot", "/a/s.png", "--bogus"])
        guard case .failure(.invalidArguments) = result else {
            return XCTFail("expected invalidArguments failure, got \(result)")
        }
    }

    func testParseArguments_DuplicateProjectFlag_Fails() {
        let result = HeadlessVerifyCLI.parseArguments(
            ["--project", "/a.patchlens", "--project", "/b.patchlens", "--screenshot", "/s.png"]
        )
        guard case .failure(.invalidArguments) = result else {
            return XCTFail("expected invalidArguments failure, got \(result)")
        }
    }

    func testParseArguments_ValueMissingAtEnd_Fails() {
        let result = HeadlessVerifyCLI.parseArguments(["--project"])
        XCTAssertEqual(result, .failure(.invalidArguments("--project requires a value")))
    }

    // MARK: - Fixture builders

    private func tempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("patchlens-headless-verify-tests")
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    /// AlignmentEstimatorTests と同じ「低周波勾配 + 高コントラストランドマーク」構造。
    /// NCC が単一の鋭いピークをロックできるだけの分散を持たせ、confidence を高く保つ。
    /// アノテーション矩形（x 110..170, y 10..50）とは重ならない配置にしてある。
    private let landmarks: [(Int, Int, Int, Int)] = [
        (40, 30, 60, 50), (180, 70, 40, 70), (90, 150, 80, 40),
        (220, 180, 50, 50), (30, 200, 40, 30), (250, 30, 30, 90)
    ]

    private let baseColor: (UInt8, UInt8, UInt8) = (51, 102, 204)

    /// `paintExtra` で指定した追加矩形（アノテーション領域の実際の色）を重ねた RGBA シーンを描く。
    private func makeScene(
        width: Int = 320, height: Int = 240,
        paintExtra: [(rect: (x: Int, y: Int, w: Int, h: Int), color: (UInt8, UInt8, UInt8))] = []
    ) -> CGImage {
        let bpp = 4, bytesPerRow = width * bpp
        var buf = [UInt8](repeating: 0, count: height * bytesPerRow)
        for y in 0..<height {
            for x in 0..<width {
                let i = y * bytesPerRow + x * bpp
                var c = baseColor
                for (bx, by, bw, bh) in landmarks where x >= bx && x < bx + bw && y >= by && y < by + bh {
                    c = (UInt8((80 + bx) % 256), UInt8((80 + by) % 256), 220)
                }
                for extra in paintExtra
                where x >= extra.rect.x && x < extra.rect.x + extra.rect.w
                    && y >= extra.rect.y && y < extra.rect.y + extra.rect.h {
                    c = extra.color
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

    private let annotationRect = (x: 110, y: 10, w: 60, h: 40)
    private let changeColor: (UInt8, UInt8, UInt8) = (220, 40, 40)

    /// `useBeforeRectOnly`: `type=remove` の正準形（afterRect/targetRect が nil, beforeRect のみ）
    /// を再現する。region(for:) の beforeRect フォールバック回帰テスト用。
    private func annotation(
        id: String, doNotChange: Bool,
        annotationMode: ProjectMode = .single,
        useBeforeRectOnly: Bool = false
    ) -> Annotation {
        let rect = RectValue(x: CGFloat(annotationRect.x), y: CGFloat(annotationRect.y),
                             width: CGFloat(annotationRect.w), height: CGFloat(annotationRect.h))
        return Annotation(
            id: id, type: useBeforeRectOnly ? .remove : (doNotChange ? .constraint : .layout),
            mode: annotationMode,
            targetRect: useBeforeRectOnly ? nil : rect,
            beforeRect: useBeforeRectOnly ? rect : nil,
            afterRect: nil, callout: nil, instruction: "make it red",
            before: nil, after: nil, priority: .medium, classification: nil,
            doNotChange: doNotChange, tags: [], status: .confirmed
        )
    }

    /// baseline（変化なし）+ screenshot（`screenshotChanged`=true ならアノテーション領域を赤へ変更）
    /// の `.patchlens` パッケージ一式を作り、`HeadlessVerifyOptions` を返す。baseline のロールは
    /// `ConformancePassRunner.baselineRole(for: mode)`（single→source, beforeAfter→after）に従う。
    private func makeFixture(
        mode: ProjectMode = .single,
        doNotChange: Bool = false,
        screenshotChanged: Bool,
        includeBaselineImage: Bool = true,
        useBeforeRectOnly: Bool = false
    ) throws -> (options: HeadlessVerifyOptions, root: URL) {
        let root = try tempDir()
        let baselineSrc = root.appendingPathComponent("baseline-source.png")
        try writePNG(makeScene(), to: baselineSrc)

        var project = ProjectDocument.empty(mode: mode)
        if includeBaselineImage {
            let role = ConformancePassRunner.baselineRole(for: mode) ?? .source
            project.images = [ImageAsset(
                id: role.rawValue, role: role, path: baselineSrc.path,
                width: 320, height: 240, scale: 1, alignmentOffset: nil
            )]
        }
        project.annotations = [annotation(
            id: "A1", doNotChange: doNotChange, annotationMode: mode, useBeforeRectOnly: useBeforeRectOnly
        )]

        let pkg = root.appendingPathComponent("proj.patchlens", isDirectory: true)
        try ProjectStore().save(project, to: pkg)

        let screenshotURL = root.appendingPathComponent("screenshot.png")
        let extra: [(rect: (x: Int, y: Int, w: Int, h: Int), color: (UInt8, UInt8, UInt8))] =
            screenshotChanged ? [(annotationRect, changeColor)] : []
        try writePNG(makeScene(paintExtra: extra), to: screenshotURL)

        return (HeadlessVerifyOptions(projectPath: pkg.path, screenshotPath: screenshotURL.path), root)
    }

    // MARK: - End-to-end: happy paths mirror ConformancePassRunner directly

    func testRun_ChangeAnnotationActuallyChanged_IsSatisfied_ExitPass() async throws {
        let (options, _) = try makeFixture(doNotChange: false, screenshotChanged: true)

        let result = try await HeadlessVerifyCLI.run(options: options)

        XCTAssertEqual(result.contractVersion, "1.0")
        XCTAssertEqual(result.verdicts.count, 1)
        XCTAssertEqual(result.verdicts[0].annotationID, "A1")
        XCTAssertEqual(result.verdicts[0].verdict, .satisfied)
        XCTAssertEqual(VerifyContract.exitCode(for: result.verdicts), .pass)
        XCTAssertEqual(result.unclearRate, 0)
    }

    func testRun_ChangeAnnotationUnchanged_IsViolated_ExitViolated() async throws {
        let (options, _) = try makeFixture(doNotChange: false, screenshotChanged: false)

        let result = try await HeadlessVerifyCLI.run(options: options)

        XCTAssertEqual(result.verdicts[0].verdict, .violated)
        XCTAssertEqual(VerifyContract.exitCode(for: result.verdicts), .violated)
    }

    func testRun_DoNotChangeUntouched_IsSatisfied() async throws {
        let (options, _) = try makeFixture(doNotChange: true, screenshotChanged: false)

        let result = try await HeadlessVerifyCLI.run(options: options)

        XCTAssertEqual(result.verdicts[0].verdict, .satisfied)
        XCTAssertEqual(VerifyContract.exitCode(for: result.verdicts), .pass)
    }

    // MARK: - beforeAfter mode end-to-end (baseline=after, docs/spec/15)

    /// beforeAfter は期待 after からの差分を未達成と判定する。
    func testRun_BeforeAfterMode_DifferenceFromExpectedAfter_IsViolated() async throws {
        let (options, _) = try makeFixture(mode: .beforeAfter, doNotChange: false, screenshotChanged: true)

        let result = try await HeadlessVerifyCLI.run(options: options)

        XCTAssertEqual(result.verdicts.count, 1)
        XCTAssertEqual(result.verdicts[0].verdict, .violated)
        XCTAssertEqual(VerifyContract.exitCode(for: result.verdicts), .violated)
    }

    func testRun_BeforeAfterMode_MatchesExpectedAfter_IsSatisfied() async throws {
        let (options, _) = try makeFixture(mode: .beforeAfter, doNotChange: false, screenshotChanged: false)
        let result = try await HeadlessVerifyCLI.run(options: options)
        XCTAssertEqual(result.verdicts.first?.verdict, .satisfied)
        XCTAssertEqual(VerifyContract.exitCode(for: result.verdicts), .pass)
    }

    func testRun_BeforeAfterMode_DoNotChangeUntouched_IsSatisfied() async throws {
        let (options, _) = try makeFixture(mode: .beforeAfter, doNotChange: true, screenshotChanged: false)

        let result = try await HeadlessVerifyCLI.run(options: options)

        XCTAssertEqual(result.verdicts.count, 1)
        XCTAssertEqual(result.verdicts[0].verdict, .satisfied)
        XCTAssertEqual(VerifyContract.exitCode(for: result.verdicts), .pass)
    }

    /// BUG regression (found by adversarial probing, fixed in ConformanceEngine.region(for:)):
    /// `type=remove` の正準形（`SampleProjectGeneratorTests` A3 参照 / 出荷中の
    /// `samples/BeforeAfter.patchlens`）は afterRect も targetRect も持たず beforeRect のみを持つ
    /// （除去後の要素に after 側の位置は定義できないため）。修正前は `region(for:)` が
    /// `afterRect ?? targetRect` しか見ておらず、この最も代表的な remove 注釈が常に verdicts から
    /// 無言で脱落していた（`.unclear` にすら現れず、conformance.md/unclearRate/exit code の
    /// どこにも痕跡が残らない）。CLI 境界（実 PNG → ProjectStore → 契約 JSON）を通しで確認する。
    func testRun_BeforeAfterMode_RemoveAnnotationOnlyBeforeRect_IsGraded_NotSilentlyDropped() async throws {
        let (options, _) = try makeFixture(
            mode: .beforeAfter, doNotChange: false, screenshotChanged: false, useBeforeRectOnly: true
        )

        let result = try await HeadlessVerifyCLI.run(options: options)

        XCTAssertEqual(result.verdicts.count, 1,
                       "a remove-type annotation with only beforeRect must appear in verdicts, not vanish silently")
        XCTAssertEqual(result.verdicts[0].annotationID, "A1")
        XCTAssertEqual(result.verdicts[0].verdict, .satisfied,
                       "beforeRect fallback must compare the removed element's old location with the expected after image")
        XCTAssertEqual(result.unclearRate, 0)
        XCTAssertEqual(VerifyContract.exitCode(for: result.verdicts), .pass)
    }

    func testRun_BeforeAfterMode_RemoveStillDiffersFromExpectedAfter_IsViolated() async throws {
        let (options, _) = try makeFixture(
            mode: .beforeAfter, doNotChange: false, screenshotChanged: true, useBeforeRectOnly: true
        )
        let result = try await HeadlessVerifyCLI.run(options: options)
        XCTAssertEqual(result.verdicts.first?.verdict, .violated)
        XCTAssertEqual(VerifyContract.exitCode(for: result.verdicts), .violated)
    }

    /// プロジェクトに before 画像を加える。beforeRect は before 画像の座標で描かれる。
    private func addBeforeImage(width: Int, height: Int, to options: HeadlessVerifyOptions, root: URL) throws {
        let beforeURL = root.appendingPathComponent("before-source.png")
        try writePNG(makeScene(width: width, height: height), to: beforeURL)
        let packageURL = URL(fileURLWithPath: options.projectPath)
        var project = try ProjectStore().load(from: packageURL)
        project.images.append(ImageAsset(
            id: "before", role: .before, path: beforeURL.path,
            width: width, height: height, scale: 1, alignmentOffset: nil
        ))
        try ProjectStore().save(project, to: packageURL)
    }

    /// before と after の画素寸法が違うと、beforeRect の数値は after 画像の別の要素を指す。
    /// その位置で after と verify を比べた結果を確定判定にせず、unclear として残す。
    func testRun_BeforeAfterMode_BeforeRectOnly_WithDifferentlySizedBefore_IsUnclear() async throws {
        let (options, root) = try makeFixture(
            mode: .beforeAfter, doNotChange: false, screenshotChanged: true, useBeforeRectOnly: true
        )
        try addBeforeImage(width: 640, height: 480, to: options, root: root)

        let result = try await HeadlessVerifyCLI.run(options: options)

        XCTAssertEqual(result.verdicts.map(\.annotationID), ["A1"], "the annotation stays visible as a verdict")
        XCTAssertEqual(result.verdicts.first?.verdict, .unclear)
        XCTAssertEqual(VerifyContract.exitCode(for: result.verdicts), .inconclusive)
    }

    /// 同寸の before なら beforeRect は after と同じ座標系なので、従来どおり採点する。
    func testRun_BeforeAfterMode_BeforeRectOnly_WithSameSizedBefore_IsGraded() async throws {
        let (options, root) = try makeFixture(
            mode: .beforeAfter, doNotChange: false, screenshotChanged: true, useBeforeRectOnly: true
        )
        try addBeforeImage(width: 320, height: 240, to: options, root: root)

        let result = try await HeadlessVerifyCLI.run(options: options)

        XCTAssertEqual(result.verdicts.first?.verdict, .violated)
    }

    // MARK: - round ≥ 2 / roundHistory: headless verify grades from current annotations regardless of round state

    /// `round`/`roundHistory` は Conformance-Driven Re-Request（収束ループ, GUI 専用）の状態で、
    /// ヘッドレス verify のグレーディング対象（`status == .confirmed` の注釈）には影響しない。
    /// round が進んだプロジェクト（フォローアップラウンド後の状態）を CLI が正しく読み込み・
    /// 採点できることを確認する（ProjectStore の round/roundHistory decode を含む配線の回帰防止）。
    func testRun_ProjectAtRound2WithRoundHistory_StillGradesCorrectly() async throws {
        let (options, _) = try makeFixture(doNotChange: false, screenshotChanged: true)
        var project = try ProjectStore().load(from: URL(fileURLWithPath: options.projectPath))
        project.round = 2
        project.roundHistory = [ConformanceRound(
            round: 1,
            verdicts: [ConformanceVerdict(annotationID: "A0", verdict: .violated, changedPixelRatio: 0.3, source: .auto)],
            resolvedCount: 0,
            residualIDs: ["A0"]
        )]
        // フォローアップラウンド後は前ラウンドの verdicts はクリアされる（ProjectViewModel+Conformance
        // の startFollowUpRound と同じ不変条件）。verify を再実行して current round の verdicts を確認する。
        project.verdicts = []
        try ProjectStore().save(project, to: URL(fileURLWithPath: options.projectPath))

        let result = try await HeadlessVerifyCLI.run(options: options)

        XCTAssertEqual(result.verdicts.count, 1)
        XCTAssertEqual(result.verdicts[0].annotationID, "A1")
        XCTAssertEqual(result.verdicts[0].verdict, .satisfied,
                       "round/roundHistory state must not interfere with current-round grading")
    }

    // MARK: - human-overridden verdicts persisted in project.json: CLI must not clobber them on disk

    /// `patchlens verify` は project.json への書き込みを一切行わない（stdout に契約 JSON を
    /// 返すだけの読み取り専用パイプライン）。GUI の Verify パネルで手動上書きされた
    /// verdict（source=.human）が project.json に永続化されていても、CLI 実行前後で
    /// ディスク上の内容が変わらないこと（human override が生き残ること）を確認する。
    /// CLI が返す in-memory の結果は常に新規採点（source=.auto）だが、それは
    /// 「再採点結果を stdout へ返す」ことと「永続状態を書き換える」ことが別である証拠。
    func testRun_HumanOverriddenVerdictsInProjectJSON_AreNotClobberedOnDisk() async throws {
        let (options, _) = try makeFixture(doNotChange: false, screenshotChanged: true)
        var project = try ProjectStore().load(from: URL(fileURLWithPath: options.projectPath))
        let humanVerdict = ConformanceVerdict(annotationID: "A1", verdict: .unclear, changedPixelRatio: 0.5, source: .human)
        project.verdicts = [humanVerdict]
        try ProjectStore().save(project, to: URL(fileURLWithPath: options.projectPath))

        let result = try await HeadlessVerifyCLI.run(options: options)

        // in-memory の stdout 結果は再採点済み（source=.auto）。
        XCTAssertEqual(result.verdicts[0].source, .auto)

        // ディスク上の project.json は CLI 実行前後で変わらない。
        let reloaded = try ProjectStore().load(from: URL(fileURLWithPath: options.projectPath))
        XCTAssertEqual(reloaded.verdicts, [humanVerdict],
                       "headless verify must never write back to project.json; persisted human overrides must survive untouched")
    }

    // MARK: - zero gradable verdicts: no confirmed annotations → vacuous pass, no NaN/crash

    /// 確定済み(confirmed)注釈が 1 件もないプロジェクト（採点対象 0 件）でも CLI が落ちず、
    /// `unclearRate` が NaN にならず（JSONEncoder は NaN を encode できずクラッシュする）、
    /// vacuous pass（exit 0）になることを確認する。
    func testRun_NoConfirmedAnnotations_IsVacuousPass_NoUnclearRateNaN() async throws {
        let (options, _) = try makeFixture(doNotChange: false, screenshotChanged: true)
        var project = try ProjectStore().load(from: URL(fileURLWithPath: options.projectPath))
        project.annotations = project.annotations.map { ann in
            var copy = ann
            copy.status = .candidate
            return copy
        }
        try ProjectStore().save(project, to: URL(fileURLWithPath: options.projectPath))

        let result = try await HeadlessVerifyCLI.run(options: options)

        XCTAssertTrue(result.verdicts.isEmpty)
        XCTAssertEqual(result.unclearRate, 0)
        XCTAssertFalse(result.unclearRate.isNaN)
        XCTAssertEqual(VerifyContract.exitCode(for: result.verdicts), .pass)

        // JSONEncoder は NaN/infinite Double のデフォルト戦略で例外を投げる。ここでエンコードが
        // 成功すること自体が「NaN が紛れ込んでいない」ことの直接証拠になる。
        XCTAssertNoThrow(try JSONEncoder().encode(result))
    }

    // MARK: - verdict keys use export display labels (docs/spec/07)

    /// 先頭の注釈を削除した後のプロジェクトでは内部 ID（A2）と表示ラベル（A1）がずれる。
    /// stdout は instructions.md と同じ表示ラベルで注釈を指さなければならない。
    func testRun_VerdictIDsUseDisplayLabelsAfterAnEarlierAnnotationWasDeleted() async throws {
        let (options, _) = try makeFixture(doNotChange: false, screenshotChanged: true)
        var project = try ProjectStore().load(from: URL(fileURLWithPath: options.projectPath))
        project.annotations[0].id = "A2"
        try ProjectStore().save(project, to: URL(fileURLWithPath: options.projectPath))

        let result = try await HeadlessVerifyCLI.run(options: options)

        XCTAssertEqual(result.verdicts.map(\.annotationID), ["A1"])
        XCTAssertEqual(result.verdicts.first?.verdict, .satisfied)
    }

    /// alignment はゼロシフト・同倍率の実登録結果を素通しする（GUI と同じ AlignmentEstimator）。
    func testRun_AlignmentReflectsRealEstimation() async throws {
        let (options, _) = try makeFixture(doNotChange: false, screenshotChanged: true)

        let result = try await HeadlessVerifyCLI.run(options: options)

        XCTAssertEqual(result.alignment.scale, 1.0, accuracy: 0.02)
        XCTAssertGreaterThanOrEqual(result.alignment.confidence, AlignmentEstimator.minimumConfidence,
                                    "structured identical-content fixture must register confidently")
    }

    // MARK: - Invalid-project → invalid-contract mapping

    func testRun_BogusProjectPath_ThrowsProjectLoadFailed() async throws {
        let root = try tempDir()
        let bogusProject = root.appendingPathComponent("does-not-exist.patchlens")
        let screenshotURL = root.appendingPathComponent("shot.png")
        try writePNG(makeScene(), to: screenshotURL)
        let options = HeadlessVerifyOptions(projectPath: bogusProject.path, screenshotPath: screenshotURL.path)

        do {
            _ = try await HeadlessVerifyCLI.run(options: options)
            XCTFail("expected projectLoadFailed to be thrown")
        } catch let error as HeadlessVerifyError {
            guard case .projectLoadFailed = error else {
                return XCTFail("expected .projectLoadFailed, got \(error)")
            }
            // 契約: HeadlessVerifyError はすべて main.swift 側で exit 3（invalid contract）に写像される
            // （docs/spec/15「不正な引数・project 読み取り不能・schema/version 不一致」）。
        }
    }

    func testRun_NewerSchemaVersion_ThrowsProjectLoadFailed() async throws {
        let (options, _) = try makeFixture(doNotChange: true, screenshotChanged: false)
        // 将来版が書いた project.json を模倣する。解釈できないキーを無視して採点してはならない。
        let jsonURL = URL(fileURLWithPath: options.projectPath).appendingPathComponent("project.json")
        var json = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: jsonURL)) as? [String: Any])
        json["schemaVersion"] = "2.0.0"
        try JSONSerialization.data(withJSONObject: json).write(to: jsonURL)

        do {
            _ = try await HeadlessVerifyCLI.run(options: options)
            XCTFail("expected projectLoadFailed to be thrown")
        } catch let error as HeadlessVerifyError {
            // main.swift はすべての HeadlessVerifyError を exit 3 に写像する（schema/version 不一致）。
            guard case .projectLoadFailed(let detail) = error else {
                return XCTFail("expected .projectLoadFailed, got \(error)")
            }
            XCTAssertTrue(detail.contains("2.0.0"), detail)
        }
    }

    func testRun_MissingScreenshotFile_ThrowsImageLoadFailed() async throws {
        let (options, root) = try makeFixture(doNotChange: false, screenshotChanged: true)
        // 実在しないスクリーンショットパスに差し替える。
        let bogusOptions = HeadlessVerifyOptions(
            projectPath: options.projectPath,
            screenshotPath: root.appendingPathComponent("missing.png").path
        )

        do {
            _ = try await HeadlessVerifyCLI.run(options: bogusOptions)
            XCTFail("expected imageLoadFailed to be thrown")
        } catch let error as HeadlessVerifyError {
            guard case .imageLoadFailed = error else {
                return XCTFail("expected .imageLoadFailed, got \(error)")
            }
        }
    }

    func testRun_ProjectMissingBaselineImage_ThrowsImageLoadFailed() async throws {
        let (options, _) = try makeFixture(doNotChange: false, screenshotChanged: true, includeBaselineImage: false)

        do {
            _ = try await HeadlessVerifyCLI.run(options: options)
            XCTFail("expected imageLoadFailed to be thrown")
        } catch let error as HeadlessVerifyError {
            guard case .imageLoadFailed = error else {
                return XCTFail("expected .imageLoadFailed, got \(error)")
            }
        }
    }

    func testRun_VariantsMode_ThrowsUnsupportedMode() async throws {
        let (options, _) = try makeFixture(mode: .variants, doNotChange: false, screenshotChanged: true)

        do {
            _ = try await HeadlessVerifyCLI.run(options: options)
            XCTFail("expected unsupportedMode to be thrown")
        } catch let error as HeadlessVerifyError {
            guard case .unsupportedMode = error else {
                return XCTFail("expected .unsupportedMode, got \(error)")
            }
        }
    }

    // MARK: - loadBaselineImage role selection matches ConformancePassRunner.baselineRole

    func testLoadBaselineImage_SingleMode_UsesSourceRole() throws {
        var project = ProjectDocument.empty(mode: .single)
        let root = try tempDir()
        let srcURL = root.appendingPathComponent("src.png")
        try writePNG(makeScene(), to: srcURL)
        project.images = [ImageAsset(id: "s", role: .source, path: srcURL.path, width: 320, height: 240, scale: 1, alignmentOffset: nil)]

        let image = try HeadlessVerifyCLI.loadBaselineImage(project: project)
        XCTAssertEqual(image.width, 320)
        XCTAssertEqual(image.height, 240)
    }

    func testLoadBaselineImage_BeforeAfterMode_UsesAfterRole() throws {
        var project = ProjectDocument.empty(mode: .beforeAfter)
        let root = try tempDir()
        let beforeURL = root.appendingPathComponent("before.png")
        let afterURL = root.appendingPathComponent("after.png")
        try writePNG(makeScene(width: 100, height: 100), to: beforeURL)
        try writePNG(makeScene(width: 320, height: 240), to: afterURL)
        project.images = [
            ImageAsset(id: "b", role: .before, path: beforeURL.path, width: 100, height: 100, scale: 1, alignmentOffset: nil),
            ImageAsset(id: "a", role: .after, path: afterURL.path, width: 320, height: 240, scale: 1, alignmentOffset: nil)
        ]

        let image = try HeadlessVerifyCLI.loadBaselineImage(project: project)
        XCTAssertEqual(image.width, 320, "beforeAfter baseline must resolve to the after image, not before")
        XCTAssertEqual(image.height, 240)
    }
}
