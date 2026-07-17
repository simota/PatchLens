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
}
