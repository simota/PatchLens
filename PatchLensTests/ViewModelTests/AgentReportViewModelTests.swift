import XCTest
@testable import PatchLens

/// Check Agent Report の ViewModel 側（docs/spec/23）: 有効化、下書きの保持範囲、書き出し後の番号の食い違いの警告。
final class AgentReportViewModelTests: XCTestCase {

    private func change(_ id: String, doNotChange: Bool = false, status: AnnotationStatus = .confirmed) -> Annotation {
        Annotation(
            id: id, type: doNotChange ? .constraint : .spacing, mode: .single,
            targetRect: RectValue(x: 0, y: 0, width: 10, height: 10),
            beforeRect: nil, afterRect: nil, callout: nil,
            instruction: "Change \(id).", before: nil, after: nil,
            priority: .medium, classification: nil, doNotChange: doNotChange,
            tags: [], status: status
        )
    }

    @MainActor
    func testAvailableOnlyWhenTheContractAsksForAReport() {
        let vm = ProjectViewModel()
        vm.project.annotations = [change("A1", status: .candidate)]
        XCTAssertFalse(vm.canCheckAgentReport)
        vm.project.annotations.append(change("A2", doNotChange: true))
        XCTAssertTrue(vm.canCheckAgentReport, "a Do Not Change area alone still asks for a confirmation")
    }

    @MainActor
    func testDraftBelongsToTheProjectItWasTypedFor() {
        let vm = ProjectViewModel()
        vm.agentReportText = "A1: changed"
        XCTAssertEqual(vm.agentReportText, "A1: changed")
        vm.project.id = UUID()
        XCTAssertEqual(vm.agentReportText, "", "another project's draft is not shown")
    }

    @MainActor
    func testCheckUsesTheCurrentProject() throws {
        let vm = ProjectViewModel()
        vm.project.annotations = [change("A1"), change("A2", doNotChange: true)]
        let check = try vm.checkAgentReport("A1: changed\nA2: untouched").get()
        XCTAssertFalse(check.needsAttention)
        XCTAssertEqual(vm.checkAgentReport(""), .failure(.emptyReport))
    }

    @MainActor
    func testNumberingNoteFollowsTheLastExport() {
        let vm = ProjectViewModel()
        vm.project.annotations = [change("A1"), change("A2"), change("A3")]
        XCTAssertNotNil(vm.agentReportNumberingNote, "without an export in this session the note explains the numbering")

        vm.lastExportLabelSnapshot = (vm.documentGeneration, vm.project.annotationDisplayLabels)
        XCTAssertNil(vm.agentReportNumberingNote, "unchanged since export")

        vm.project.annotations.swapAt(0, 1)
        XCTAssertNotNil(vm.agentReportNumberingNote, "reordering moves the IDs the agent received")

        vm.project.annotations.swapAt(0, 1)
        vm.project.annotations.removeLast()
        XCTAssertNotNil(vm.agentReportNumberingNote, "a deleted change is still in the agent's contract")
    }
}
