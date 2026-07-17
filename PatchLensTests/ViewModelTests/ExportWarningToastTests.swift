import XCTest
@testable import PatchLens

/// `lastExportWarningMessage` — Export で人間向け副産物（human_summary.md / human_annotated.png）
/// だけが失敗したときの非ブロッキング通知状態（ToolbarView.exportPackage が ExportResult.humanReadableError
/// から立てる）。UX-4 の削除トーストと同じ「ViewModel の Published プロパティ → View が onChange で
/// 拾って自動消滅トーストを出す」パターン（EditorView）なので、ここでは ViewModel 側の状態契約のみ検証する。
final class ExportWarningToastTests: XCTestCase {

    @MainActor
    func testLastExportWarningMessage_DefaultsToNil() {
        let vm = ProjectViewModel()
        XCTAssertNil(vm.lastExportWarningMessage, "Export 前は未設定")
    }

    @MainActor
    func testLastExportWarningMessage_CanBeSetAndCleared() {
        let vm = ProjectViewModel()

        vm.lastExportWarningMessage = "human_annotated.png could not be written."
        XCTAssertEqual(vm.lastExportWarningMessage, "human_annotated.png could not be written.")

        // EditorView の自動消滅タイマーが完了後に行うのと同じ nil クリア。
        vm.lastExportWarningMessage = nil
        XCTAssertNil(vm.lastExportWarningMessage)
    }
}
