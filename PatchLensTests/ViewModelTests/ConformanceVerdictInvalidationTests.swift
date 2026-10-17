import XCTest
import CoreGraphics
@testable import PatchLens

/// 完了済み判定は採点時の注釈にだけ有効。編集による失効と、正しい組の復元を区別する。
final class ConformanceVerdictInvalidationTests: XCTestCase {
    func testAnnotationEditsInvalidateOnlyTheirAutomaticOrHumanVerdicts() {
        let edits: [(String, (inout Annotation) -> Void)] = [
            ("constraint", { $0.doNotChange = true }),
            ("geometry", { $0.targetRect?.x += 8 }),
            ("status", { $0.status = .ignored }),
            ("instruction", { $0.instruction = "Use the revised spacing." }),
            ("type", { $0.type = .style }),
            ("priority", { $0.priority = .high }),
            ("numeric intent", {
                $0.numericDelta = NumericDelta(property: "padding", beforeValue: 8, afterValue: 16, unit: "px")
            })
        ]
        for source in [VerdictSource.auto, .human] {
            for (description, edit) in edits {
                var project = gradedProject(source: source)
                let otherVerdict = project.verdicts.filter { $0.annotationID == "A2" }
                let history = project.roundHistory

                edit(&project.annotations[0])

                XCTAssertEqual(project.verdicts, otherVerdict, "\(source.rawValue): \(description)")
                XCTAssertEqual(project.roundHistory, history, "過去ラウンドの採点記録は変更しない")
            }
        }
    }

    func testReplacingOrRemovingAnnotationsInvalidatesOnlyAffectedVerdicts() {
        var project = gradedProject()
        let original = project
        var replacement = project.annotations[0]
        replacement.instruction = "Use the new requirement."
        project.annotations = [replacement, project.annotations[1]]
        XCTAssertEqual(project.verdicts, original.verdicts.filter { $0.annotationID == "A2" })

        project = original
        project.annotations.removeAll { $0.id == "A1" }
        XCTAssertEqual(project.verdicts, original.verdicts.filter { $0.annotationID == "A2" })
    }

    func testNoOpReorderingAndAddingUnrelatedAnnotationsPreserveVerdicts() {
        var project = gradedProject()
        let originalVerdicts = project.verdicts
        let annotations = project.annotations
        project.annotations = annotations
        project.annotations[0].instruction = annotations[0].instruction
        project.annotations[0].targetRect?.x += 0
        project.annotations.reverse()
        project.annotations.append(annotation("A3"))

        XCTAssertEqual(project.verdicts, originalVerdicts)
    }

    func testProjectMetadataEditsPreserveVerdicts() {
        var project = gradedProject()
        let originalVerdicts = project.verdicts
        project.title = "Renamed project"
        project.goal = "Updated project description"
        project.preparedBy = "Reviewer"

        XCTAssertEqual(project.verdicts, originalVerdicts)
    }

    func testDuplicateAnnotationIDsDoNotTrapDuringInvalidation() throws {
        var project = gradedProject()
        let otherVerdict = project.verdicts.filter { $0.annotationID == "A2" }
        let duplicate = project.annotations[0]
        project.annotations.append(duplicate)

        XCTAssertEqual(project.verdicts, otherVerdict, "曖昧になった ID の判定は維持しない")
        let data = try JSONEncoder().encode(project)
        XCTAssertThrowsError(try JSONDecoder().decode(ProjectDocument.self, from: data),
                             "重複 ID の既存の保存・読込検証も維持する")
    }

    func testRestoringWholeDocumentAndDecodingPreserveValidVerdicts() throws {
        let original = gradedProject(source: .human)
        XCTAssertEqual(original.verdicts.count, 2, "初期化された注釈と判定の組は失効させない")
        var project = original
        project.annotations[0].doNotChange = true
        XCTAssertEqual(project.verdicts.count, 1)

        project = original
        XCTAssertEqual(project.verdicts, original.verdicts)
        let decoded = try JSONDecoder().decode(ProjectDocument.self, from: JSONEncoder().encode(original))
        XCTAssertEqual(decoded, original, "デコードは注釈編集ではなく、保存された組全体の復元")
    }

    @MainActor
    func testViewModelEditsInvalidateVerdictsAndUndoRedoRestoreMatchingState() {
        let original = gradedProject(source: .human)
        let vm = ProjectViewModel(project: original)
        vm.updateDoNotChange(true, for: "A1")
        XCTAssertNil(vm.verdict(for: "A1"))
        XCTAssertEqual(vm.verdict(for: "A2"), original.verdicts[1])
        let edited = vm.project

        vm.undo()
        XCTAssertEqual(vm.project, original)
        vm.redo()
        XCTAssertEqual(vm.project, edited)
        XCTAssertNil(vm.verdict(for: "A1"), "Redo が失効した判定だけを復活させてはならない")
    }

    @MainActor
    func testViewModelNoOpAndTitleEditsPreserveVerdicts() {
        let original = gradedProject()
        let vm = ProjectViewModel(project: original)
        vm.updateDoNotChange(false, for: "A1")
        vm.updateInstruction(original.annotations[0].instruction, for: "A1")
        vm.updateAnnotationStatus(.confirmed, for: "A1")
        vm.updateTitle("Renamed project")

        XCTAssertEqual(vm.project.verdicts, original.verdicts)
    }

    @MainActor
    func testSaveOpenPreservesValidVerdictsAndDoesNotReviveInvalidatedOnes() throws {
        let package = FileManager.default.temporaryDirectory
            .appendingPathComponent("verdict-invalidation-\(UUID().uuidString).patchlens", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: package) }
        let original = gradedProject()
        let vm = ProjectViewModel(project: original)
        try vm.saveProject(to: package)
        XCTAssertEqual(vm.project.verdicts, original.verdicts)

        let reopened = ProjectViewModel()
        try reopened.openProject(at: package)
        XCTAssertEqual(reopened.project.verdicts, original.verdicts)
        reopened.updateAnnotationStatus(.ignored, for: "A1")
        XCTAssertNil(reopened.verdict(for: "A1"))
        try reopened.saveProject(to: package)

        try vm.openProject(at: package)
        XCTAssertNil(vm.verdict(for: "A1"))
        XCTAssertEqual(vm.verdict(for: "A2"), original.verdicts[1])
        XCTAssertEqual(vm.project.roundHistory, original.roundHistory)
    }

    @MainActor
    func testKeepUnchangedEditRequiresRegradingBeforeChangedRegionIsViolated() async throws {
        let baseline = try solidImage(gray: 0.1)
        let verify = try solidImage(gray: 0.9)
        let alignment = AlignmentResult(offset: PointValue(x: 0, y: 0), scale: 1, confidence: 1)
        var project = ProjectDocument.empty()
        project.annotations = [annotation("A1")]
        let initialVerdicts = try await ConformancePassRunner.grade(
            project: project, baseline: baseline, verify: verify, alignment: alignment
        )
        project.verdicts = initialVerdicts
        let vm = ProjectViewModel(project: project)
        XCTAssertEqual(vm.verdict(for: "A1")?.verdict, .satisfied)

        vm.updateDoNotChange(true, for: "A1")
        XCTAssertNil(vm.verdict(for: "A1"))
        XCTAssertFalse(MarkdownRenderer().renderConformance(project: vm.project).contains("- Verdict: satisfied"))

        let updatedVerdicts = try await ConformancePassRunner.grade(
            project: vm.project, baseline: baseline, verify: verify, alignment: alignment
        )
        vm.project.verdicts = updatedVerdicts
        XCTAssertEqual(vm.verdict(for: "A1")?.verdict, .violated)
        XCTAssertTrue(MarkdownRenderer().renderConformance(project: vm.project).contains("## Violated Constraints"))
    }

    private func gradedProject(source: VerdictSource = .auto) -> ProjectDocument {
        let verdicts = [
            ConformanceVerdict(annotationID: "A1", verdict: .satisfied, changedPixelRatio: 0.3, source: source),
            ConformanceVerdict(annotationID: "A2", verdict: .unclear, changedPixelRatio: 0.05, source: .human)
        ]
        return ProjectDocument(
            id: UUID(), schemaVersion: ProjectDocument.currentSchemaVersion, title: "Graded project", goal: "",
            mode: .single, images: [], annotations: [annotation("A1"), annotation("A2")],
            annotationSeq: 2, diffGroups: [], zoomInsets: [], verdicts: verdicts, round: 2,
            roundHistory: [ConformanceRound(round: 1, verdicts: verdicts, resolvedCount: 1, residualIDs: ["A2"])],
            exportConfig: .default
        )
    }

    private func annotation(_ id: String) -> Annotation {
        Annotation(
            id: id, type: .layout, mode: .single,
            targetRect: RectValue(x: 0, y: 0, width: 32, height: 32),
            beforeRect: nil, afterRect: nil, callout: nil, instruction: "Change \(id).",
            before: nil, after: nil, priority: .medium, classification: nil,
            doNotChange: false, tags: [], status: .confirmed
        )
    }

    private func solidImage(gray: CGFloat) throws -> CGImage {
        let context = try XCTUnwrap(CGContext(
            data: nil, width: 32, height: 32, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        context.setFillColor(CGColor(gray: gray, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: 32, height: 32))
        return try XCTUnwrap(context.makeImage())
    }
}
