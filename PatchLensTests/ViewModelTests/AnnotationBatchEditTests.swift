import XCTest
import CoreGraphics
@testable import PatchLens

/// 複数選択の一括編集・複製・並び替え（ProjectViewModel+BatchEdit）。
/// debounce に依存せず、各操作が自前で確定する Undo ステップを検証する。
@MainActor
final class AnnotationBatchEditTests: XCTestCase {

    private let mapper = CoordinateMapper(viewOrigin: .zero, zoom: 1.0, imageScale: 1.0)

    /// 200x200 の single 画像に 3 件の矩形注釈（A1, A2, A3）を持つ ViewModel。
    private func makeViewModel(count: Int = 3) throws -> (ProjectViewModel, [Annotation.ID]) {
        let vm = ProjectViewModel()
        vm.newProject(mode: .single)
        vm.project.images = [
            ImageAsset(id: "src", role: .source, path: "/dev/null/src.png",
                       width: 200, height: 200, scale: 1, alignmentOffset: nil)
        ]
        var ids: [Annotation.ID] = []
        for index in 0..<count {
            let annotation = try XCTUnwrap(vm.addRectangleAnnotation(
                viewRect: CGRect(x: 10 + CGFloat(index) * 40, y: 10, width: 30, height: 20), mapper: mapper))
            vm.updateInstruction("Instruction \(index + 1)", for: annotation.id)
            ids.append(annotation.id)
        }
        vm.commitUndoCheckpoint()
        return (vm, ids)
    }

    // MARK: - Selection

    func testSetAnnotationSelectionKeepsPrimaryAndIgnoresUnknownIDs() throws {
        let (vm, ids) = try makeViewModel()
        vm.selectAnnotation(ids[1])
        vm.setAnnotationSelection([ids[0], ids[1], "A999"])
        XCTAssertEqual(vm.selectedAnnotationIDs, [ids[0], ids[1]])
        XCTAssertEqual(vm.selectedAnnotationID, ids[1], "primary selection stays when still selected")
        XCTAssertTrue(vm.hasMultipleAnnotationSelection)
        XCTAssertEqual(vm.selectedAnnotationIDsInOrder, [ids[0], ids[1]])

        vm.setAnnotationSelection([ids[2]])
        XCTAssertEqual(vm.selectedAnnotationID, ids[2])
        XCTAssertFalse(vm.hasMultipleAnnotationSelection)

        vm.setAnnotationSelection([])
        XCTAssertNil(vm.selectedAnnotationID)
        XCTAssertTrue(vm.selectedAnnotationIDs.isEmpty)
    }

    // MARK: - Bulk edit

    func testBulkStatusPriorityAndIntentApplyToSelectionOnly() throws {
        let (vm, ids) = try makeViewModel()
        vm.setAnnotationSelection([ids[0], ids[2]])

        XCTAssertEqual(vm.applyBulkEdit(.priority(.low)), 2)
        XCTAssertEqual(vm.project.annotations.map(\.priority), [.low, .medium, .low])

        XCTAssertEqual(vm.applyBulkEdit(.doNotChange(true)), 2)
        XCTAssertEqual(vm.project.annotations.map(\.doNotChange), [true, false, true])
        XCTAssertEqual(vm.project.annotations[0].type, .constraint, "same rule as the single editor")
        XCTAssertEqual(vm.project.annotations[0].constraintReason, .other)

        XCTAssertEqual(vm.applyBulkEdit(.status(.candidate, exclusionReason: nil)), 2)
        XCTAssertEqual(vm.project.annotations.map(\.status), [.candidate, .confirmed, .candidate])
    }

    func testBulkExcludeWritesSharedReasonOrKeepsExistingReasons() throws {
        let (vm, ids) = try makeViewModel()
        vm.updateAnnotationStatus(.ignored, for: ids[0])
        vm.updateExclusionReason("Already handled", for: ids[0])
        vm.setAnnotationSelection([ids[0], ids[1]])

        XCTAssertEqual(vm.missingExclusionReasonCount(in: [ids[0], ids[1]]), 1)
        vm.applyBulkEdit(.status(.ignored, exclusionReason: "   "))
        XCTAssertEqual(vm.project.annotations[0].exclusionReason, "Already handled", "blank reason keeps existing reasons")
        XCTAssertNil(vm.project.annotations[1].exclusionReason)
        XCTAssertEqual(vm.exportReadiness.invalidExclusionCount, 1, "the gate still asks for the missing reason")

        vm.applyBulkEdit(.status(.ignored, exclusionReason: "Out of scope"))
        XCTAssertEqual(vm.project.annotations[0].exclusionReason, "Out of scope")
        XCTAssertEqual(vm.project.annotations[1].exclusionReason, "Out of scope")
        XCTAssertEqual(vm.exportReadiness.invalidExclusionCount, 0)

        vm.applyBulkEdit(.status(.confirmed, exclusionReason: nil))
        XCTAssertNil(vm.project.annotations[0].exclusionReason, "including clears the exclusion reason")
    }

    func testBulkEditIsOneUndoStep() throws {
        let (vm, ids) = try makeViewModel()
        let before = vm.project
        vm.setAnnotationSelection(Set(ids))
        vm.applyBulkEdit(.type(.style))
        XCTAssertTrue(vm.project.annotations.allSatisfy { $0.type == .style })
        vm.undo()
        XCTAssertEqual(vm.project.annotations, before.annotations)
        vm.redo()
        XCTAssertTrue(vm.project.annotations.allSatisfy { $0.type == .style })
    }

    // MARK: - Duplicate

    func testDuplicateInsertsCopyAfterSourceAndSelectsIt() throws {
        let (vm, ids) = try makeViewModel()
        vm.project.relations = [Relation(id: "R1", from: ids[0], to: ids[1], kind: .align, axis: .top)]
        vm.selectAnnotation(ids[0])

        let created = vm.duplicateSelectedAnnotations()

        XCTAssertEqual(created.count, 1)
        let copyID = try XCTUnwrap(created.first)
        XCTAssertFalse(ids.contains(copyID), "copies get a fresh, never-reused ID")
        XCTAssertEqual(vm.project.annotations.map(\.id), [ids[0], copyID, ids[1], ids[2]])
        XCTAssertEqual(vm.project.annotationDisplayLabel(for: copyID), "A2", "copy reads right after its source")
        let copy = try XCTUnwrap(vm.project.annotations.first { $0.id == copyID })
        XCTAssertEqual(copy.instruction, "Instruction 1")
        XCTAssertEqual(copy.status, .candidate, "copies need review before export")
        XCTAssertEqual(copy.targetRect?.x, (vm.project.annotations[0].targetRect?.x ?? 0) + AnnotationBatchEditor.duplicateStep)
        XCTAssertEqual(vm.selectedAnnotationID, copyID)
        XCTAssertEqual(vm.project.relations.count, 1, "relations are not copied")
        XCTAssertFalse(vm.exportReadiness.canExport, "the needs-work copy blocks export until reviewed")
    }

    func testDuplicateMultipleSelectionAndUndo() throws {
        let (vm, ids) = try makeViewModel()
        let before = vm.project.annotations
        vm.setAnnotationSelection([ids[0], ids[2]])

        let created = vm.duplicateSelectedAnnotations()

        XCTAssertEqual(created.count, 2)
        XCTAssertEqual(vm.project.annotations.map(\.id), [ids[0], created[0], ids[1], ids[2], created[1]])
        XCTAssertEqual(vm.selectedAnnotationIDs, Set(created))

        vm.undo()
        XCTAssertEqual(vm.project.annotations, before)
        // 新規 ID は Undo 後も再利用しない（StableAnnotationID の規約）。
        vm.selectAnnotation(ids[0])
        let again = vm.duplicateSelectedAnnotations()
        XCTAssertFalse(again.contains { created.contains($0) })
    }

    func testDuplicateWithoutSelectionOrCapacityDoesNothing() throws {
        let (vm, ids) = try makeViewModel()
        vm.selectAnnotation(nil)
        XCTAssertTrue(vm.duplicateSelectedAnnotations().isEmpty)
        XCTAssertFalse(vm.canDuplicateSelectedAnnotations)

        vm.selectAnnotation(ids[0])
        vm.project.annotationSeq = Int.max
        XCTAssertFalse(vm.canDuplicateSelectedAnnotations)
        XCTAssertTrue(vm.duplicateSelectedAnnotations().isEmpty)
        XCTAssertEqual(vm.project.annotations.count, 3)
    }

    // MARK: - Reorder

    func testMoveChangesDisplayLabelsButNotIDsOrReferences() throws {
        let (vm, ids) = try makeViewModel()
        vm.project.relations = [Relation(id: "R1", from: ids[0], to: ids[2], kind: .align, axis: .top)]
        vm.selectAnnotation(ids[2])

        XCTAssertTrue(vm.canMoveSelectedAnnotations(.up))
        XCTAssertFalse(vm.canMoveSelectedAnnotations(.down))
        XCTAssertTrue(vm.moveSelectedAnnotations(.top))

        XCTAssertEqual(vm.project.annotations.map(\.id), [ids[2], ids[0], ids[1]])
        XCTAssertEqual(vm.project.annotationDisplayLabel(for: ids[2]), "A1")
        XCTAssertEqual(vm.project.relations.first?.to, ids[2], "internal references are stable")
        XCTAssertEqual(vm.selectedAnnotationID, ids[2], "selection follows the moved change")
        XCTAssertFalse(vm.moveSelectedAnnotations(.top), "already first")

        vm.undo()
        XCTAssertEqual(vm.project.annotations.map(\.id), ids)
    }

    func testMoveOrderReachesInstructionsMarkdown() throws {
        let (vm, ids) = try makeViewModel()
        vm.selectAnnotation(ids[2])
        vm.moveSelectedAnnotations(.top)

        let markdown = try MarkdownRenderer().render(project: vm.project, imageSize: CGSize(width: 200, height: 200))
        let first = try XCTUnwrap(markdown.range(of: "Instruction 3"))
        let second = try XCTUnwrap(markdown.range(of: "Instruction 1"))
        XCTAssertLessThan(first.lowerBound, second.lowerBound, "instructions.md follows the Changes order")
    }
}
