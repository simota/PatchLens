import XCTest
import CoreGraphics
import ImageIO
@testable import PatchLens

/// mode-aware tool gating（CanvasTool.isAvailable(in:) / ProjectViewModel.setEditorMode）の
/// リグレッションテスト。arrow/text/freehand は single モードの target rect にしか
/// 描画・ヒットテストされないため（AnnotatedCanvasView+Gestures.swift の `rectRole != .target` ガード
/// 等）、他モードで選ばれたままだと操作不能なツールが残ってしまう。
final class CanvasToolGatingTests: XCTestCase {

    // MARK: - Fixtures

    /// EditorMode は CaseIterable ではないため、新規ケース追加時はここも更新が要る
    /// （ProjectViewModel.swift の enum EditorMode と対にして保守する）。
    private static let allModes: [EditorMode] = [.single, .beforeAfter, .variants]

    /// single モード専用ツール（isAvailable(in:) の唯一の判定源に対する期待値）。
    private static let singleOnlyTools: Set<CanvasTool> = [.arrow, .text, .freehand]

    private func makeFixturePNG(width: Int = 16, height: Int = 16) throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("patchlens-canvas-tool-gating", isDirectory: true)
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let url = dir.appendingPathComponent("shot.png")
        let ctx = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                            bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.setFillColor(CGColor(red: 0.4, green: 0.4, blue: 0.4, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
        let image = ctx.makeImage()!
        let dest = CGImageDestinationCreateWithURL(url as CFURL, "public.png" as CFString, 1, nil)!
        CGImageDestinationAddImage(dest, image, nil)
        XCTAssertTrue(CGImageDestinationFinalize(dest))
        return url
    }

    private func tempPackage() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("patchlens-canvas-tool-gating-pkg", isDirectory: true)
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("proj.patchlens", isDirectory: true)
    }

    // MARK: - 1. Exhaustive matrix: CanvasTool.isAvailable(in:)

    /// 全 13 ツール × 全 3 モードを総当たりし、single 専用の 3 ツール以外は常に true であることを保証する。
    /// CanvasTool に新規ケースが増えると CaseIterable 経由でここも自動的に対象へ入るため、
    /// singleOnlyTools への追記漏れがあれば即座に失敗する。
    func testIsAvailable_ExhaustiveMatrix() {
        for tool in CanvasTool.allCases {
            for mode in Self.allModes {
                let expected = Self.singleOnlyTools.contains(tool) ? (mode == .single) : true
                XCTAssertEqual(tool.isAvailable(in: mode), expected,
                               "\(tool).isAvailable(in: \(mode)) が期待値と不一致")
            }
        }
    }

    /// beforeAfter / variants で使用不可なツール集合が、正確に {arrow, text, freehand} と一致すること
    /// （redaction はパネルごとのマスクとして全モードで使える, docs/spec/07）。
    func testIsAvailable_UnavailableSetIsExactlySingleOnlyTools() {
        for mode in [EditorMode.beforeAfter, .variants] {
            let unavailable = Set(CanvasTool.allCases.filter { !$0.isAvailable(in: mode) })
            XCTAssertEqual(unavailable, Self.singleOnlyTools,
                           "\(mode) で使用不可なツール集合が single 専用 3 種と一致しない: \(unavailable)")
        }
    }

    /// single モードでは全ツールが使用可能であること。
    func testIsAvailable_RedactionAvailableInEveryMode() {
        for mode in Self.allModes {
            XCTAssertTrue(CanvasTool.redaction.isAvailable(in: mode), "マスクは \(mode) でも描ける")
        }
    }

    func testIsAvailable_AllToolsAvailableInSingleMode() {
        for tool in CanvasTool.allCases {
            XCTAssertTrue(tool.isAvailable(in: .single), "\(tool) は single では常に使用可能なはず")
        }
    }

    // MARK: - 2. Mode-transition fallback: 画像取り込み（single → beforeAfter）

    @MainActor
    func testLoadImageBeforeAfter_IncompatibleToolFallsBackToSelect() async throws {
        let vm = ProjectViewModel()
        vm.newProject(mode: .single)
        vm.selectTool(.arrow)

        try await vm.loadImage(at: try makeFixturePNG(), as: .before)

        XCTAssertEqual(vm.editorMode, .beforeAfter)
        XCTAssertEqual(vm.canvasState.tool, .select, "arrow は beforeAfter で使用不可のため select にフォールバックする")
    }

    @MainActor
    func testLoadImageBeforeAfter_CompatibleToolIsPreserved() async throws {
        let vm = ProjectViewModel()
        vm.newProject(mode: .single)
        vm.selectTool(.pin)

        try await vm.loadImage(at: try makeFixturePNG(), as: .before)

        XCTAssertEqual(vm.editorMode, .beforeAfter)
        XCTAssertEqual(vm.canvasState.tool, .pin, "pin は beforeAfter でも使用可能なため維持される")
    }

    // MARK: - 2. Mode-transition fallback: variants 有効化（single → variants）

    @MainActor
    func testImportImageAsNewVariant_IncompatibleToolFallsBackToSelect() async throws {
        let vm = ProjectViewModel()
        vm.newProject(mode: .single)
        vm.selectTool(.text)

        try await vm.importImageAsNewVariant(at: try makeFixturePNG())

        XCTAssertEqual(vm.editorMode, .variants)
        XCTAssertEqual(vm.canvasState.tool, .select, "text は variants で使用不可のため select にフォールバックする")
    }

    @MainActor
    func testImportImageAsNewVariant_CompatibleToolIsPreserved() async throws {
        let vm = ProjectViewModel()
        vm.newProject(mode: .single)
        vm.selectTool(.rectangle)

        try await vm.importImageAsNewVariant(at: try makeFixturePNG())

        XCTAssertEqual(vm.editorMode, .variants)
        XCTAssertEqual(vm.canvasState.tool, .rectangle, "rectangle は variants でも使用可能なため維持される")
    }

    // MARK: - 2. Mode-transition fallback: openProject

    @MainActor
    func testOpenProject_IncompatibleToolFallsBackToSelect() throws {
        let pkg = try tempPackage()
        let saver = ProjectViewModel()
        saver.newProject(mode: .beforeAfter)
        try saver.saveProject(to: pkg)

        let vm = ProjectViewModel()
        vm.newProject(mode: .single)
        vm.selectTool(.freehand)

        try vm.openProject(at: pkg)

        // 実際の駆動源は setEditorMode のフォールバックではなく、直後の
        // `canvasState = CanvasState()` による全体リセット（下の
        // ResetsToolToSelectEvenWhenPriorToolWasCompatible テスト参照）。
        // 結果として select になる点は変わらないため、非互換ツールでも select であることを確認する。
        XCTAssertEqual(vm.editorMode, .beforeAfter)
        XCTAssertEqual(vm.canvasState.tool, .select, "freehand は beforeAfter で使用不可であり、select になる")
    }

    /// openProject は setEditorMode 直後に `canvasState = CanvasState()` で
    /// キャンバス状態全体を初期化する（ProjectViewModel+ProjectIO.swift）。そのため
    /// setEditorMode のツール可否フォールバックが働く前に tool は無条件で .select に戻り、
    /// 互換ツールであっても「維持」はされない（新規オープンでキャンバスを一新する仕様どおり）。
    @MainActor
    func testOpenProject_ResetsToolToSelectEvenWhenPriorToolWasCompatible() throws {
        let pkg = try tempPackage()
        let saver = ProjectViewModel()
        saver.newProject(mode: .beforeAfter)
        try saver.saveProject(to: pkg)

        let vm = ProjectViewModel()
        vm.newProject(mode: .single)
        vm.selectTool(.zoomInset)   // beforeAfter でも使用可能なツール

        try vm.openProject(at: pkg)

        XCTAssertEqual(vm.editorMode, .beforeAfter)
        XCTAssertEqual(vm.canvasState.tool, .select,
                       "openProject は canvasState を丸ごと初期化するため、互換ツールでも select に戻る")
    }

    // MARK: - 2. Mode-transition fallback: newProject

    @MainActor
    func testNewProject_IncompatibleToolFallsBackToSelect() {
        let vm = ProjectViewModel()
        vm.newProject(mode: .single)
        vm.selectTool(.arrow)

        vm.newProject(mode: .variants)

        // newProject も canvasState を丸ごと初期化するため select になる（詳細は
        // ResetsToolToSelectEvenWhenPriorToolWasCompatible 参照）。非互換ツールでも同じ結果。
        XCTAssertEqual(vm.editorMode, .variants)
        XCTAssertEqual(vm.canvasState.tool, .select, "arrow は variants で使用不可であり、select になる")
    }

    /// newProject も openProject と同様に setEditorMode 直後に canvasState を丸ごと
    /// 初期化するため、互換ツールであっても select に戻る（新規ドキュメントでキャンバスを
    /// 一新する仕様どおり。openProject の同挙動と対にして保守する）。
    @MainActor
    func testNewProject_ResetsToolToSelectEvenWhenPriorToolWasCompatible() {
        let vm = ProjectViewModel()
        vm.newProject(mode: .single)
        vm.selectTool(.move)   // beforeAfter でも使用可能なツール

        vm.newProject(mode: .beforeAfter)

        XCTAssertEqual(vm.editorMode, .beforeAfter)
        XCTAssertEqual(vm.canvasState.tool, .select,
                       "newProject は canvasState を丸ごと初期化するため、互換ツールでも select に戻る")
    }

    // MARK: - 3. Adversarial edges

    /// 連続 2 回のモード切替（single(text) → beforeAfter → variants）を経ても、
    /// 各段階のフォールバック結果が正しく積み重なること。
    @MainActor
    func testSetEditorMode_RapidDoubleModeSwitch_FallsBackThenStaysSelect() {
        let vm = ProjectViewModel()
        vm.newProject(mode: .single)
        vm.selectTool(.text)

        vm.setEditorMode(.beforeAfter)
        XCTAssertEqual(vm.canvasState.tool, .select, "1 回目の切替: text は beforeAfter で使用不可のためフォールバック")

        vm.setEditorMode(.variants)
        XCTAssertEqual(vm.editorMode, .variants)
        XCTAssertEqual(vm.canvasState.tool, .select, "2 回目の切替: select は全モードで使用可能なため維持される")
    }

    /// フォールバックで失ったツールは、元のモードへ戻しても自動復元されない
    /// （setEditorMode は現在ツールの可否だけを見る単純なガードであり、履歴を持たない）。
    @MainActor
    func testSetEditorMode_RapidDoubleModeSwitch_ReturningToSingleDoesNotRestoreOriginalTool() {
        let vm = ProjectViewModel()
        vm.newProject(mode: .single)
        vm.selectTool(.arrow)

        vm.setEditorMode(.beforeAfter)   // arrow -> select にフォールバック
        vm.setEditorMode(.single)        // single へ戻す

        XCTAssertEqual(vm.canvasState.tool, .select,
                       "single に戻してもフォールバックで失った arrow は自動復元されない")
    }

    /// 同一モードへの setEditorMode 呼び出しはツールを変更しない。
    @MainActor
    func testSetEditorMode_SameMode_ToolIsPreserved() {
        let vm = ProjectViewModel()
        vm.newProject(mode: .single)
        vm.selectTool(.arrow)

        vm.setEditorMode(.single)

        XCTAssertEqual(vm.editorMode, .single)
        XCTAssertEqual(vm.canvasState.tool, .arrow, "同一モードへの再設定はツールへ影響しない")
    }

    /// correspondence は全モードで使用可能なのでツールは維持するが、
    /// 異なるモードの画像参照を誤結合しないよう未確定エンドポイントは破棄する。
    @MainActor
    func testSetEditorMode_ClearsPendingCorrespondenceEvenWhenToolStaysAvailable() {
        let vm = ProjectViewModel()
        vm.newProject(mode: .single)
        vm.selectTool(.correspondence)
        vm.pendingCorrespondenceReference = CorrespondenceEndpoint(
            imageRef: ImageRef(kind: .role, value: "before"),
            rect: RectValue(x: 0, y: 0, width: 10, height: 10)
        )

        vm.setEditorMode(.beforeAfter)

        XCTAssertEqual(vm.canvasState.tool, .correspondence, "correspondence は使用可能なため維持される")
        XCTAssertNil(vm.pendingCorrespondenceReference,
                     "モードを跨いだ未確定 correspondence は引き継がない")
    }

    /// 一方 fallback が発生した場合は selectTool 経由で pending 状態がクリアされる。
    @MainActor
    func testSetEditorMode_FallbackClearsPendingRelationViaSelectTool() {
        let vm = ProjectViewModel()
        vm.newProject(mode: .single)
        vm.selectTool(.arrow)
        // arrow は relation の pending とは無関係だが、フォールバック時に selectTool(.select) が
        // 呼ばれることを pendingRelationFromID のクリアで確認する（selectTool の副作用契約）。
        vm.pendingRelationFromID = "A1"

        vm.setEditorMode(.beforeAfter)

        XCTAssertEqual(vm.canvasState.tool, .select)
        XCTAssertNil(vm.pendingRelationFromID, "フォールバックは selectTool を経由するため pending 状態もクリアされる")
    }

    // MARK: - 4. Uniqueness guards

    /// accessibilityIdentifierSuffix が全ツールで一意であること（ToolbarView の
    /// "tool-\(suffix)" 識別子が衝突すると UI テストが誤った要素を掴む）。
    func testAccessibilityIdentifierSuffix_UniqueAcrossAllTools() {
        let suffixes = CanvasTool.allCases.map { $0.accessibilityIdentifierSuffix }
        XCTAssertEqual(Set(suffixes).count, suffixes.count, "accessibilityIdentifierSuffix に重複がある: \(suffixes)")
    }

    /// accessibilityIdentifierSuffix が kebab-case（小文字英字とハイフンのみ、先頭/末尾ハイフンなし）であること。
    func testAccessibilityIdentifierSuffix_IsKebabCaseFormat() {
        let kebabRegex = try! NSRegularExpression(pattern: "^[a-z]+(-[a-z]+)*$")
        for tool in CanvasTool.allCases {
            let suffix = tool.accessibilityIdentifierSuffix
            let range = NSRange(suffix.startIndex..., in: suffix)
            XCTAssertNotNil(kebabRegex.firstMatch(in: suffix, range: range),
                            "\(tool) の accessibilityIdentifierSuffix '\(suffix)' が kebab-case ではない")
        }
    }
}
