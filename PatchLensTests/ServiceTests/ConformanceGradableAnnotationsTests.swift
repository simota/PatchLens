import XCTest
@testable import PatchLens

/// Verify パネルの Run 可否・結果一覧・手動上書きが使う採点対象の規則（docs/spec/15「採点対象」）。
/// View に同じ条件を書かず `ConformancePassRunner.gradableAnnotations(in:)` に集約したことの回帰確認。
final class ConformanceGradableAnnotationsTests: XCTestCase {
    func testOnlyConfirmedGradableAnnotationsAreIncluded() {
        let project = makeProject(annotations: [
            annotation("A1", type: .layout, status: .confirmed),
            annotation("A2", type: .layout, status: .candidate),
            annotation("A3", type: .layout, status: .ignored),
            annotation("A4", type: .note, status: .confirmed),
            annotation("A5", type: .note, status: .confirmed, doNotChange: true),
            annotation("A6", type: .constraint, status: .confirmed, doNotChange: true)
        ])

        XCTAssertEqual(ConformancePassRunner.gradableAnnotations(in: project).map(\.id), ["A1", "A5", "A6"])
    }

    func testNotesOnlyProjectHasNothingToGrade() {
        let project = makeProject(annotations: [annotation("A1", type: .note, status: .confirmed)])

        XCTAssertTrue(ConformancePassRunner.gradableAnnotations(in: project).isEmpty)
    }

    private func makeProject(annotations: [Annotation]) -> ProjectDocument {
        ProjectDocument(
            id: UUID(), schemaVersion: ProjectDocument.currentSchemaVersion, title: "Gradable", goal: "",
            mode: .single, images: [], annotations: annotations,
            annotationSeq: annotations.count, diffGroups: [], zoomInsets: [], exportConfig: .default
        )
    }

    private func annotation(
        _ id: String, type: AnnotationType, status: AnnotationStatus, doNotChange: Bool = false
    ) -> Annotation {
        Annotation(
            id: id, type: type, mode: .single,
            targetRect: RectValue(x: 0, y: 0, width: 32, height: 32),
            beforeRect: nil, afterRect: nil, callout: nil, instruction: "Instruction for \(id).",
            before: nil, after: nil, priority: .medium, classification: nil,
            doNotChange: doNotChange, tags: [], status: status
        )
    }
}
