import XCTest
@testable import PatchLens

/// `ambiguous-target` 診断の文面・重大度・対象（docs/spec/09）。ReadabilityDiagnostics は CoreText を使うため
/// Linux の portable テストでは実行されない（まとまりの判定は CodeHintTests で Linux でも確認する）。
final class CodeHintDiagnosticsTests: XCTestCase {

    private func project(_ annotations: [Annotation]) -> ProjectDocument {
        var project = ProjectDocument.empty()
        project.annotations = annotations
        project.annotationSeq = annotations.count
        return project
    }

    private func hint(_ kind: CodeHint.Kind, _ value: String) -> CodeHint { CodeHint(kind: kind, value: value) }

    private func annotation(id: String, codeHints: [CodeHint]?) -> Annotation {
        Annotation(
            id: id, type: .copy, mode: .single,
            targetRect: RectValue(x: 10, y: 20, width: 100, height: 30),
            beforeRect: nil, afterRect: nil, callout: nil,
            instruction: "Change the label.", before: nil, after: nil, priority: .medium,
            classification: nil, doNotChange: false, tags: [], status: .confirmed,
            codeHints: codeHints
        )
    }

    private func ambiguous(_ document: ProjectDocument) -> [ReadabilityDiagnostics.Diagnostic] {
        ReadabilityDiagnostics().run(on: document).filter { $0.code == "ambiguous-target" }
    }

    private func change(_ id: String, text: [String]?, hints: [CodeHint]? = nil,
                        status: AnnotationStatus = .confirmed) -> Annotation {
        var result = annotation(id: id, codeHints: hints)
        result.visibleText = text
        result.status = status
        return result
    }

    func testSameVisibleTextWithoutHintsSuggestsCodeHintsWithoutBlockingExport() {
        let document = project([change("A1", text: ["Sign in"]), change("A2", text: ["Help"]),
                                change("A3", text: ["Sign in"])])
        let found = ambiguous(document)
        XCTAssertEqual(found.count, 1)
        XCTAssertEqual(found.first?.severity, .info)
        XCTAssertEqual(found.first?.annotationID, "A1")
        XCTAssertEqual(found.first?.blocksExport, false)
        XCTAssertTrue(found.first?.message.hasPrefix("A1, A3 show the same text \"Sign in\"") ?? false, found.first?.message ?? "")
    }

    func testTheDiagnosticPointsAtTheFirstChangeThatStillLacksHints() {
        let document = project([change("A1", text: ["Sign in"], hints: [hint(.component, "HeaderSignIn")]),
                                change("A2", text: ["Sign in"])])
        XCTAssertEqual(ambiguous(document).first?.annotationID, "A2")
    }

    func testNoDiagnosticWhenEveryChangeHasHintsTextDiffersOrOnlyDraftsMatch() {
        XCTAssertTrue(ambiguous(project([
            change("A1", text: ["Sign in"], hints: [hint(.component, "HeaderSignIn")]),
            change("A2", text: ["Sign in"], hints: [hint(.component, "FormSignIn")]),
        ])).isEmpty)
        // 行の集合が違えば別の要素（部分一致では報告しない）。
        XCTAssertTrue(ambiguous(project([change("A1", text: ["Sign in"]), change("A2", text: ["Sign in", "Help"])])).isEmpty)
        XCTAssertTrue(ambiguous(project([change("A1", text: ["Sign in"]),
                                         change("A2", text: ["Sign in"], status: .candidate)])).isEmpty)
        XCTAssertTrue(ambiguous(project([change("A1", text: nil), change("A2", text: nil)])).isEmpty)
    }

    func testMultiLineTextIsQuotedByItsFirstLine() {
        let text = ["Sign in", "Forgot password?"]
        let found = ambiguous(project([change("A1", text: text), change("A2", text: text)]))
        XCTAssertTrue(found.first?.message.contains("\"Sign in\" (+1 lines)") ?? false, found.first?.message ?? "")
    }
}
