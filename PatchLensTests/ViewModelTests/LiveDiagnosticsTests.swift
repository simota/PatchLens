import XCTest
import CoreGraphics
@testable import PatchLens

/// F1 — 著作中リアルタイム診断（liveDiagnostics）の回帰テスト。
/// HUD はこの計算結果を表示するだけなので、ロジックの正しさはここで担保する。
final class LiveDiagnosticsTests: XCTestCase {

    @MainActor
    private func makeVM() -> ProjectViewModel {
        let vm = ProjectViewModel()
        vm.newProject(mode: .single)
        vm.project.images = [
            ImageAsset(id: "src", role: .source, path: "/dev/null/src.png",
                       width: 200, height: 200, scale: 1, alignmentOffset: nil)
        ]
        return vm
    }

    // MARK: - 問題なしのプロジェクトは空診断

    @MainActor
    func testCleanProjectHasNoDiagnostics() {
        let vm = makeVM()
        // 指示文ありの確定注釈は empty-instruction を出さない。
        // doNotChange 制約を 1 件含める（無いと spec 09 の no-constraint(info) が正当に発火するため、
        // 「整合的なプロジェクト」の模範形は変更禁止領域も表明している）。重ならない位置に置き
        // constraint-conflict を避ける。
        vm.project.annotations = [
            Annotation(
                id: "A1", type: .layout, mode: .single,
                targetRect: RectValue(x: 0, y: 0, width: 150, height: 150),
                beforeRect: nil, afterRect: nil, callout: nil,
                instruction: "Tighten the spacing here.", before: nil, after: nil,
                priority: .medium, classification: nil,
                doNotChange: false, tags: [], status: .confirmed
            ),
            Annotation(
                id: "A2", type: .constraint, mode: .single,
                targetRect: RectValue(x: 160, y: 160, width: 30, height: 30),
                beforeRect: nil, afterRect: nil, callout: nil,
                instruction: "Keep the logo untouched.", before: nil, after: nil,
                priority: .medium, classification: nil,
                doNotChange: true, tags: [], status: .confirmed
            )
        ]
        XCTAssertTrue(vm.liveDiagnostics.isEmpty, "整合的なプロジェクトは診断を出さない")
    }

    // MARK: - 空指示の確定注釈は warning を出す（著作中に検出）

    @MainActor
    func testEmptyInstructionSurfacedLive() {
        let vm = makeVM()
        vm.project.annotations = [
            Annotation(
                id: "A1", type: .layout, mode: .single,
                targetRect: RectValue(x: 0, y: 0, width: 150, height: 150),
                beforeRect: nil, afterRect: nil, callout: nil,
                instruction: "", before: nil, after: nil,
                priority: .medium, classification: nil,
                doNotChange: false, tags: [], status: .confirmed
            )
        ]
        let diags = vm.liveDiagnostics
        XCTAssertTrue(diags.contains { $0.code == "empty-instruction" && $0.annotationID == "A1" },
                      "空指示の確定注釈は著作中に warning が出る")
    }

    // MARK: - ExportPreview と同一条件（exportConfig 込み）で評価される

    @MainActor
    func testLiveDiagnosticsMatchExportTime() {
        let vm = makeVM()
        vm.project.annotations = [
            Annotation(
                id: "A1", type: .layout, mode: .single,
                targetRect: RectValue(x: 0, y: 0, width: 150, height: 150),
                beforeRect: nil, afterRect: nil, callout: nil,
                instruction: "", before: nil, after: nil,
                priority: .medium, classification: nil,
                doNotChange: false, tags: [], status: .confirmed
            )
        ]
        let live = vm.liveDiagnostics
        let exportTime = ReadabilityDiagnostics().run(on: vm.project, config: vm.project.exportConfig)
        XCTAssertEqual(live, exportTime, "live と export 時の診断は同一（同じロジック・同条件）")
    }

    // MARK: - 同一 project の結果は再利用し、変更（注釈・exportConfig・文書差し替え）では必ず再評価する

    @MainActor
    func testLiveDiagnosticsReevaluateAfterEveryProjectChange() {
        let vm = makeVM()
        func assertFresh(_ message: String, file: StaticString = #filePath, line: UInt = #line) {
            let fresh = ReadabilityDiagnostics().run(on: vm.project, config: vm.project.exportConfig)
            XCTAssertEqual(vm.liveDiagnostics, fresh, message, file: file, line: line)
            XCTAssertEqual(vm.exportReadiness.blockingDiagnosticCount, fresh.filter(\.blocksExport).count,
                           message, file: file, line: line)
            XCTAssertEqual(vm.liveDiagnostics, fresh, "2 回目の参照も同じ結果: \(message)", file: file, line: line)
        }
        vm.project.annotations = [
            Annotation(
                id: "A1", type: .layout, mode: .single,
                targetRect: RectValue(x: 0, y: 0, width: 150, height: 150),
                beforeRect: nil, afterRect: nil, callout: nil,
                instruction: "", before: nil, after: nil,
                priority: .medium, classification: nil,
                doNotChange: false, tags: [], status: .confirmed
            )
        ]
        assertFresh("空指示")
        XCTAssertTrue(vm.liveDiagnostics.contains { $0.code == "empty-instruction" })

        vm.project.annotations[0].instruction = "Tighten the spacing here."
        assertFresh("指示文を入力")
        XCTAssertFalse(vm.liveDiagnostics.contains { $0.code == "empty-instruction" },
                       "直前の結果を使い回さない")

        vm.project.exportConfig.outputWidth = 200
        assertFresh("exportConfig の変更")

        vm.project.annotations[0].instruction = ""
        vm.project.annotations[0].instruction = "Tighten the spacing here."
        assertFresh("同じ値に戻した")

        vm.newProject(mode: .single)
        assertFresh("文書の差し替え")
    }

    // MARK: - 候補注釈は個別に診断されない（confirmed のみが出力対象）

    @MainActor
    func testCandidateAnnotationNotDiagnosedIndividually() {
        let vm = makeVM()
        vm.project.annotations = [
            Annotation(
                id: "A1", type: .layout, mode: .single,
                targetRect: RectValue(x: 0, y: 0, width: 150, height: 150),
                beforeRect: nil, afterRect: nil, callout: nil,
                instruction: "", before: nil, after: nil,
                priority: .medium, classification: nil,
                doNotChange: false, tags: [], status: .candidate
            )
        ]
        let diags = vm.liveDiagnostics
        // 候補注釈 A1 自身を指す診断（empty-instruction 等）は出ない。
        XCTAssertFalse(diags.contains { $0.annotationID == "A1" },
                       "候補注釈は出力対象外のため個別診断されない")
        // ただし confirmed が 0 件のため、プロジェクト単位の empty-human-summary 警告は出る（既存挙動）。
        XCTAssertTrue(diags.contains { $0.code == "empty-human-summary" },
                      "確定注釈ゼロは empty-human-summary を出す（HUD が著作中に提示）")
    }
}
