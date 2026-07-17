import XCTest
@testable import PatchLens

/// F4 Constraint Audit Trail: conformance.md の "Violated Constraints" セクション（docs/spec/15）。
///
/// - `doNotChange=true` かつ verdict=violated の組み合わせだけが載ること。
/// - 0 件のときはセクションごと省略されること（空セクションを出さない）。
/// - 注釈 ID 昇順（numeric-aware、A2 < A10）で並ぶこと。
/// - `doNotChange=false` の通常 violated 注釈は含まれないこと。
final class MarkdownRendererViolatedConstraintsTests: XCTestCase {

    private func makeAnnotation(
        id: String,
        instruction: String = "Do not change this region.",
        doNotChange: Bool,
        rect: RectValue = RectValue(x: 10, y: 20, width: 100, height: 50)
    ) -> Annotation {
        Annotation(
            id: id, type: doNotChange ? .constraint : .style, mode: .single,
            targetRect: rect, beforeRect: nil, afterRect: nil, callout: nil,
            instruction: instruction,
            before: nil, after: nil, priority: .medium,
            classification: nil, doNotChange: doNotChange, tags: [], status: .confirmed
        )
    }

    private func makeProject(
        annotations: [Annotation],
        verdicts: [ConformanceVerdict]
    ) -> ProjectDocument {
        var project = ProjectDocument.empty()
        project.annotations = annotations
        project.verdicts = verdicts
        return project
    }

    // MARK: - Section present with correct rows

    func testViolatedConstraints_ConstraintViolated_SectionIncludesRow() {
        let annotation = makeAnnotation(id: "A1", instruction: "Do not change the logo color.", doNotChange: true)
        let project = makeProject(
            annotations: [annotation],
            verdicts: [ConformanceVerdict(annotationID: "A1", verdict: .violated,
                                           changedPixelRatio: 0.42, source: .auto)]
        )

        let md = MarkdownRenderer().renderConformance(project: project)

        XCTAssertTrue(md.contains("## Violated Constraints"))
        XCTAssertTrue(md.contains("### A1"))
        XCTAssertTrue(md.contains("- Instruction: Do not change the logo color."))
        XCTAssertTrue(md.contains("- Changed pixels: 42%"))
        XCTAssertTrue(md.contains("- Source: auto"))
        XCTAssertTrue(md.contains("- Rect (image px): x=10, y=20, w=100, h=50"))

        // 冒頭に出る: ヘッダ直下・注釈別詳細（"## A1"）より前。
        // 探索文字列は先頭改行込みの "\n## A1" を使う点に注意: 素の "## A1" は
        // "### A1"（このセクション自身の見出し、3 連ハッシュ）の 2〜6 文字目に部分一致して
        // しまい、誤って自セクション内でヒットする。先頭に "\n" を含めることで、その部分一致を
        // 排除し、本当の per-annotation 見出し（2 連ハッシュ）だけを拾う。
        guard let sectionRange = md.range(of: "## Violated Constraints"),
              let detailRange = md.range(of: "\n## A1") else {
            return XCTFail("both sections must be present")
        }
        XCTAssertTrue(sectionRange.lowerBound < detailRange.lowerBound,
                      "Violated Constraints must render before per-annotation detail sections")
    }

    // MARK: - Section absent when there are zero violated constraints

    func testViolatedConstraints_NoneViolated_SectionOmitted() {
        let annotation = makeAnnotation(id: "A1", doNotChange: true)
        let project = makeProject(
            annotations: [annotation],
            verdicts: [ConformanceVerdict(annotationID: "A1", verdict: .satisfied,
                                           changedPixelRatio: 0.0, source: .auto)]
        )

        let md = MarkdownRenderer().renderConformance(project: project)
        XCTAssertFalse(md.contains("## Violated Constraints"),
                       "an empty Violated Constraints section must never be rendered")
    }

    // MARK: - Non-constraint violated annotations are excluded

    func testViolatedConstraints_OrdinaryViolatedAnnotation_Excluded() {
        let annotation = makeAnnotation(id: "A1", doNotChange: false)
        let project = makeProject(
            annotations: [annotation],
            verdicts: [ConformanceVerdict(annotationID: "A1", verdict: .violated,
                                           changedPixelRatio: 0.5, source: .auto)]
        )

        let md = MarkdownRenderer().renderConformance(project: project)
        XCTAssertFalse(md.contains("## Violated Constraints"),
                       "an ordinary (non-constraint) violated annotation must not surface this section")
        // 通常の per-annotation セクションには依然として現れる。
        XCTAssertTrue(md.contains("## A1"))
        XCTAssertTrue(md.contains("- Verdict: violated"))
    }

    // MARK: - Deterministic ordering: annotation ID ascending, numeric-aware

    func testViolatedConstraints_MultipleConstraints_OrderedNumericAware() {
        // Internal annotation IDs "A10"/"A2" — deliberately chosen so that a *lexicographic*
        // string sort ("A10" < "A2", since '1' < '2') disagrees with the correct numeric-aware
        // sort (2 < 10). `annotations` is also intentionally ordered [id A10, id A2], so display
        // labels ("A1"/"A2") are assigned by array position and do NOT match the internal-ID
        // ordering either — this isolates the sort as operating on `verdict.annotationID`
        // (VerifyContract.sortedAscending), not on array position or display label.
        let annotationWithInternalID10 = makeAnnotation(id: "A10", doNotChange: true)
        let annotationWithInternalID2 = makeAnnotation(id: "A2", doNotChange: true)
        let project = makeProject(
            annotations: [annotationWithInternalID10, annotationWithInternalID2],
            verdicts: [
                ConformanceVerdict(annotationID: "A10", verdict: .violated,
                                   changedPixelRatio: 0.3, source: .auto),
                ConformanceVerdict(annotationID: "A2", verdict: .violated,
                                   changedPixelRatio: 0.4, source: .human)
            ]
        )

        let md = MarkdownRenderer().renderConformance(project: project)

        // Display labels: id "A10" -> "A1" (array index 0), id "A2" -> "A2" (array index 1).
        // Numeric-aware ID order is [A2, A10], so the row for id "A2" (labeled "A2") must render
        // before the row for id "A10" (labeled "A1").
        guard let firstRowRange = md.range(of: "### A2"), let secondRowRange = md.range(of: "### A1") else {
            return XCTFail("both constraint rows must be present")
        }
        XCTAssertTrue(firstRowRange.lowerBound < secondRowRange.lowerBound,
                      "rows must be ordered by numeric-aware annotation ID (internal id A2 before A10), " +
                      "not by array position or lexicographic string order")
    }

    // MARK: - Mixed: constraint + ordinary violated, only constraint surfaces

    func testViolatedConstraints_MixedAnnotations_OnlyConstraintInSection() {
        let constraintAnnotation = makeAnnotation(id: "A1", instruction: "Keep brand color.", doNotChange: true)
        let ordinaryAnnotation = makeAnnotation(id: "A2", doNotChange: false)
        let project = makeProject(
            annotations: [constraintAnnotation, ordinaryAnnotation],
            verdicts: [
                ConformanceVerdict(annotationID: "A1", verdict: .violated,
                                   changedPixelRatio: 0.2, source: .auto),
                ConformanceVerdict(annotationID: "A2", verdict: .violated,
                                   changedPixelRatio: 0.6, source: .auto)
            ]
        )

        let md = MarkdownRenderer().renderConformance(project: project)

        XCTAssertTrue(md.contains("## Violated Constraints"))
        XCTAssertTrue(md.contains("### A1"))
        XCTAssertFalse(md.contains("### A2"), "ordinary violated annotation must not get a constraint row")
    }

    // MARK: - source=human is rendered verbatim (not silently coerced to auto)

    func testViolatedConstraints_HumanSourceVerdict_RendersHumanSource() {
        let annotation = makeAnnotation(id: "A1", doNotChange: true)
        let project = makeProject(
            annotations: [annotation],
            verdicts: [ConformanceVerdict(annotationID: "A1", verdict: .violated,
                                           changedPixelRatio: 0.5, source: .human)]
        )

        let md = MarkdownRenderer().renderConformance(project: project)

        XCTAssertTrue(md.contains("## Violated Constraints"))
        XCTAssertTrue(md.contains("- Source: human"),
                      "a human manual-override verdict must surface as source=human, not be coerced to auto")
    }

    // MARK: - doNotChange=true annotation with no matching verdict entry is simply absent

    func testViolatedConstraints_ConstraintWithNoVerdictEntry_NotIncluded() {
        // Annotation is a constraint but was never scored (e.g. rect unscoreable, or verify
        // hasn't run yet) — no ConformanceVerdict exists for it at all.
        let unscored = makeAnnotation(id: "A1", doNotChange: true)
        let project = makeProject(annotations: [unscored], verdicts: [])

        let md = MarkdownRenderer().renderConformance(project: project)

        // No verdicts at all short-circuits to "(no verdicts)" — confirm no crash and no section.
        XCTAssertTrue(md.contains("_(no verdicts)_"))
        XCTAssertFalse(md.contains("## Violated Constraints"))
    }

    func testViolatedConstraints_ConstraintWithNoVerdict_OtherAnnotationScored_NotIncluded() {
        // Constraint annotation A1 has no verdict; unrelated annotation A2 does. A1 must not
        // spuriously appear in the Violated Constraints section just because verdicts is non-empty.
        let unscoredConstraint = makeAnnotation(id: "A1", doNotChange: true)
        let scoredOrdinary = makeAnnotation(id: "A2", doNotChange: false)
        let project = makeProject(
            annotations: [unscoredConstraint, scoredOrdinary],
            verdicts: [ConformanceVerdict(annotationID: "A2", verdict: .satisfied,
                                           changedPixelRatio: 0.3, source: .auto)]
        )

        let md = MarkdownRenderer().renderConformance(project: project)

        XCTAssertFalse(md.contains("## Violated Constraints"),
                       "an unscored constraint must not surface a Violated Constraints section")
    }

    // MARK: - Orphan verdict (stale annotationID with no matching annotation) is skipped, not crashing

    func testViolatedConstraints_OrphanVerdict_NoMatchingAnnotation_Skipped() {
        // A verdict references an annotation ID that no longer exists in project.annotations
        // (e.g. the annotation was deleted after verify ran). Must not crash and must not appear.
        let project = makeProject(annotations: [], verdicts: [
            ConformanceVerdict(annotationID: "A1", verdict: .violated, changedPixelRatio: 0.9, source: .auto)
        ])

        let md = MarkdownRenderer().renderConformance(project: project)

        XCTAssertFalse(md.contains("## Violated Constraints"),
                       "a verdict with no matching annotation cannot be known to be a constraint, so it must be excluded")
    }

    // MARK: - No rect at all: row renders without a Rect line, no crash

    func testViolatedConstraints_NoRectAtAll_OmitsRectLineWithoutCrashing() {
        let annotation = Annotation(
            id: "A1", type: .constraint, mode: .single,
            targetRect: nil, beforeRect: nil, afterRect: nil, callout: nil,
            instruction: "Do not touch this.",
            before: nil, after: nil, priority: .medium,
            classification: nil, doNotChange: true, tags: [], status: .confirmed
        )
        let project = makeProject(
            annotations: [annotation],
            verdicts: [ConformanceVerdict(annotationID: "A1", verdict: .violated,
                                           changedPixelRatio: 0.2, source: .auto)]
        )

        let md = MarkdownRenderer().renderConformance(project: project)

        XCTAssertTrue(md.contains("## Violated Constraints"))
        XCTAssertTrue(md.contains("### A1"))
        XCTAssertFalse(md.contains("- Rect (image px):"),
                       "no rect exists on any of the three fallback fields, so the Rect line must be omitted entirely")
    }

    // MARK: - beforeAfter mode, type=remove: afterRect/targetRect nil, falls back to beforeRect

    func testViolatedConstraints_BeforeAfterModeRemoveType_FallsBackToBeforeRect() {
        // A "do not remove this" constraint that WAS removed: after removal there is no after-side
        // location, so afterRect and targetRect are both nil and the row must fall back to beforeRect
        // (docs/spec/15 §採点対象 — same fallback ConformanceEngine.region(for:) uses).
        let annotation = Annotation(
            id: "A1", type: .remove, mode: .beforeAfter,
            targetRect: nil, beforeRect: RectValue(x: 5, y: 6, width: 40, height: 30), afterRect: nil,
            callout: nil,
            instruction: "Do not remove the footer disclaimer.",
            before: nil, after: nil, priority: .high,
            classification: nil, doNotChange: true, tags: [], status: .confirmed
        )
        let project = makeProject(
            annotations: [annotation],
            verdicts: [ConformanceVerdict(annotationID: "A1", verdict: .violated,
                                           changedPixelRatio: 0.95, source: .auto)]
        )

        let md = MarkdownRenderer().renderConformance(project: project)

        XCTAssertTrue(md.contains("## Violated Constraints"))
        XCTAssertTrue(md.contains("- Rect (image px): x=5, y=6, w=40, h=30"),
                      "with afterRect and targetRect both nil, the beforeRect fallback must be used")
    }

    // MARK: - Instruction with newlines and markdown-significant characters stays one line

    func testViolatedConstraints_InstructionWithNewlinesAndMarkdownChars_FlattenedToOneLine() {
        let rawInstruction = "Do not change this.\n## Fake heading\n- fake bullet\n`code` and | pipe"
        let annotation = makeAnnotation(id: "A1", instruction: rawInstruction, doNotChange: true)
        let project = makeProject(
            annotations: [annotation],
            verdicts: [ConformanceVerdict(annotationID: "A1", verdict: .violated,
                                           changedPixelRatio: 0.5, source: .auto)]
        )

        let md = MarkdownRenderer().renderConformance(project: project)
        let lines = md.components(separatedBy: "\n")

        // The instruction must render as a single "- Instruction: ..." line with newlines
        // collapsed to spaces, so embedded "## " / "- " text can never inject a spurious
        // markdown heading or list item at the start of a line.
        XCTAssertTrue(lines.contains(
            "- Instruction: Do not change this. ## Fake heading - fake bullet `code` and | pipe"))
        XCTAssertFalse(lines.contains("## Fake heading"),
                       "embedded '## ' text must never become a real heading line")
        XCTAssertFalse(lines.contains("- fake bullet"),
                       "embedded '- ' text must never become a real list item line")
    }
}
