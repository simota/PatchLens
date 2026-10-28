import XCTest
import CoreGraphics
@testable import PatchLens

/// 保存 → 開くで、タイトル・モード・注釈データが ViewModel に反映されることの回帰テスト。
/// 併せて、アプリ全体で単一の共有 VM（ProjectViewModel.shared）を参照する契約を確認する
/// （保存/開くが見えているウィンドウに反映されない二重 VM 問題の防止）。
final class OpenProjectReflectionTests: XCTestCase {

    private func tempPackage() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("patchlens-open-reflect")
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("proj.patchlens", isDirectory: true)
    }

    /// saveProject で書き出した内容が、別 VM の openProject で title / mode / 注釈として反映される。
    @MainActor
    func testSaveThenOpenReflectsTitleAndData() throws {
        let pkg = try tempPackage()

        let saver = ProjectViewModel()
        saver.newProject(mode: .beforeAfter)
        saver.project.title = "Login Spacing Fix"
        saver.project.annotations = [
            Annotation(id: "A1", type: .spacing, mode: .beforeAfter,
                       targetRect: nil, beforeRect: RectValue(x: 1, y: 2, width: 3, height: 4),
                       afterRect: RectValue(x: 1, y: 8, width: 3, height: 4), callout: nil,
                       instruction: "Move the button down.", before: nil, after: nil,
                       priority: .high, classification: nil, doNotChange: false,
                       tags: [], status: .confirmed)
        ]
        try saver.saveProject(to: pkg)

        // 別インスタンスへ開く（= 別ウィンドウ相当）。
        let opener = ProjectViewModel()
        XCTAssertEqual(opener.project.title, "Untitled", "開く前は既定タイトル")
        try opener.openProject(at: pkg)

        XCTAssertEqual(opener.project.title, "Login Spacing Fix", "title が反映される")
        XCTAssertEqual(opener.project.mode, .beforeAfter, "mode が反映される")
        XCTAssertEqual(opener.editorMode, .beforeAfter, "editorMode も同期される")
        XCTAssertEqual(opener.project.annotations.map { $0.id }, ["A1"], "注釈データが反映される")
        XCTAssertEqual(opener.project.annotations.first?.instruction, "Move the button down.")
    }

    /// 共有 VM はプロセス内で常に同一インスタンス（App シーン・フォールバック・File メニューが共有）。
    @MainActor
    func testSharedViewModelIsStableSingleton() {
        XCTAssertTrue(ProjectViewModel.shared === ProjectViewModel.shared)
    }

    /// 同梱見本は未保存の新規ドキュメントとして開き、同梱物へ書き戻す保存先を持たない。
    /// 開いた直後に書き出しゲートを通る（空状態から Visual Preflight へそのまま進める）。
    @MainActor
    func testOpenSampleProjectOpensBundledContractAsUntitled() throws {
        let vm = ProjectViewModel()
        vm.newProject(mode: .variants)

        try vm.openSampleProject()

        XCTAssertNil(vm.currentFileURL, "Save must ask for a location instead of writing into the app bundle")
        XCTAssertFalse(vm.hasUnsavedChanges)
        XCTAssertEqual(vm.editorMode, .single)
        XCTAssertEqual(vm.project.annotations.map(\.id), ["A1", "A2", "A3"])
        XCTAssertEqual(vm.project.annotations.filter(\.doNotChange).map(\.id), ["A3"])
        XCTAssertNotNil(vm.image(for: .source), "The bundled synthetic screenshot must load")
        XCTAssertTrue(vm.exportReadiness.canExport)
    }

    /// before/after と variants の空状態から開く見本も、そのモードで未保存のまま開き、書き出しゲートを通る。
    @MainActor
    func testOpenSampleProjectOpensEachModeContract() throws {
        let cases: [(ProjectViewModel.SampleContract, ProjectMode)] = [
            (.beforeAfter, .beforeAfter),
            (.variants, .variants)
        ]
        for (sample, mode) in cases {
            let vm = ProjectViewModel()
            try vm.openSampleProject(sample)

            XCTAssertNil(vm.currentFileURL, "\(sample)")
            XCTAssertEqual(vm.project.mode, mode)
            XCTAssertEqual(vm.project.annotations.filter(\.doNotChange).count, 1, "\(sample)")
            XCTAssertTrue(vm.exportReadiness.canExport, "\(sample)")
        }
    }
}
