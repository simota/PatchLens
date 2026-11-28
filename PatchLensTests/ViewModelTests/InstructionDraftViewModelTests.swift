import XCTest
import CoreGraphics
@testable import PatchLens

/// 指示文の下書きの入口（ProjectViewModel+InstructionDraft）。単体は手入力と同じ規則、一括は空の指示文だけを
/// 埋めて状態を変えない。どちらも 1 つの Undo ステップ。
@MainActor
final class InstructionDraftViewModelTests: XCTestCase {

    private let mapper = CoordinateMapper(viewOrigin: .zero, zoom: 1.0, imageScale: 1.0)

    private func makeViewModel(scale: Double = 1) throws -> (ProjectViewModel, [Annotation.ID]) {
        let vm = ProjectViewModel()
        vm.newProject(mode: .single)
        vm.project.images = [
            ImageAsset(id: "src", role: .source, path: "/dev/null/src.png",
                       width: 200, height: 200, scale: scale, alignmentOffset: nil)
        ]
        var ids: [Annotation.ID] = []
        for index in 0..<3 {
            let annotation = try XCTUnwrap(vm.addRectangleAnnotation(
                viewRect: CGRect(x: 10 + CGFloat(index) * 40, y: 10, width: 30, height: 20), mapper: mapper))
            ids.append(annotation.id)
        }
        // A1: 数値デルタあり（下書き可）、A2: 種類だけ（下書き不可）、A3: remove（下書き可）。
        vm.updateNumericDelta(NumericDelta(property: "padding", beforeValue: 8, afterValue: 16, unit: "px"), for: ids[0])
        vm.updateAnnotation(id: ids[2], type: .remove, priority: .medium)
        vm.commitUndoCheckpoint()
        return (vm, ids)
    }

    func testSingleDraftUsesTypingRulesAndIsOneUndoStep() throws {
        let (vm, ids) = try makeViewModel()
        XCTAssertEqual(vm.instructionDraft(for: ids[0]), "Increase padding from 8px to 16px.")
        XCTAssertNil(vm.instructionDraft(for: ids[1]))

        XCTAssertTrue(vm.applyInstructionDraft(for: ids[0]))
        XCTAssertEqual(vm.project.annotations[0].instruction, "Increase padding from 8px to 16px.")
        XCTAssertEqual(vm.project.annotations[0].status, .confirmed, "same as typing an instruction")
        XCTAssertNil(vm.instructionDraft(for: ids[0]), "no draft once the instruction matches it")
        XCTAssertFalse(vm.applyInstructionDraft(for: ids[1]))

        vm.undo()
        XCTAssertEqual(vm.project.annotations[0].instruction, "")
        XCTAssertEqual(vm.project.annotations[0].status, .candidate)
    }

    func testBulkDraftFillsOnlyEmptyDraftableAndKeepsStatus() throws {
        let (vm, ids) = try makeViewModel()
        vm.updateInstruction("Keep my words", for: ids[2])
        vm.commitUndoCheckpoint()
        vm.selectAnnotation(nil)
        XCTAssertEqual(vm.missingInstructionDraftTargets, [ids[0]])

        XCTAssertEqual(vm.draftMissingInstructions(), 1)
        XCTAssertEqual(vm.project.annotations.map(\.instruction),
                       ["Increase padding from 8px to 16px.", "", "Keep my words"])
        XCTAssertEqual(vm.project.annotations[0].status, .candidate, "bulk drafts still need review")
        XCTAssertEqual(vm.lastInstructionDraftMessage,
                       "Drafted 1 instruction — \u{2318}Z to undo. 1 still needs work: review the text, then mark it Included.")
        XCTAssertTrue(vm.missingInstructionDraftTargets.isEmpty)

        vm.undo()
        XCTAssertEqual(vm.project.annotations[0].instruction, "")
    }

    func testBulkDraftScopeIsTheSelectionWhenThereIsOne() throws {
        let (vm, ids) = try makeViewModel()
        vm.setAnnotationSelection([ids[1], ids[2]])
        XCTAssertEqual(vm.missingInstructionDraftTargets, [ids[2]])
        XCTAssertEqual(vm.draftMissingInstructions(), 1)
        XCTAssertEqual(vm.project.annotations[0].instruction, "", "outside the selection")
        XCTAssertEqual(vm.project.annotations[2].instruction, "Remove this element.")
    }

    func testMoveDraftUsesSourceImageScale() throws {
        let (vm, ids) = try makeViewModel(scale: 2)
        vm.updateAnnotation(id: ids[1], type: .move, priority: .medium)
        vm.project.annotations[1].moveDelta = MoveDelta(dx: 0, dy: 48)
        XCTAssertEqual(vm.instructionDraft(for: ids[1]), "Move this element 24pt (48px in the screenshot) down.")
    }

    func testMessageWording() {
        XCTAssertEqual(ProjectViewModel.instructionDraftMessage(drafted: 3, needsWork: 0),
                       "Drafted 3 instructions — \u{2318}Z to undo.")
        XCTAssertEqual(ProjectViewModel.instructionDraftMessage(drafted: 3, needsWork: 2),
                       "Drafted 3 instructions — \u{2318}Z to undo. 2 still need work: review the text, then mark it Included.")
    }
}
