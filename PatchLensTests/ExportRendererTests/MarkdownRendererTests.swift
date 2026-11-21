import XCTest
import CoreGraphics
@testable import PatchLens

/// Markdown 出力の ID と文言の整合性（docs/spec/10 テスト対象）。
final class MarkdownRendererTests: XCTestCase {

    // MARK: - Helpers

    private func makeAnnotation(
        id: String,
        priority: AnnotationPriority = .medium,
        doNotChange: Bool = false,
        targetRect: RectValue? = nil
    ) -> Annotation {
        Annotation(
            id: id, type: .spacing, mode: .single,
            targetRect: targetRect, beforeRect: nil, afterRect: nil, callout: nil,
            instruction: "Instruction for \(id).",
            before: nil, after: nil, priority: priority,
            classification: nil, doNotChange: doNotChange, tags: [], status: .confirmed
        )
    }

    // MARK: - Existing behaviour (updated for new imageSize parameter)

    func testRendersConfirmedChangeAndConstraint() throws {
        var project = ProjectDocument.empty()
        project.goal = "Fix login spacing"
        project.annotations = [
            Annotation(
                id: "A1", type: .spacing, mode: .single,
                targetRect: RectValue(x: 1, y: 2, width: 3, height: 4),
                beforeRect: nil, afterRect: nil, callout: nil,
                instruction: "Move button down.",
                before: nil, after: nil, priority: .high,
                classification: nil, doNotChange: false, tags: [], status: .confirmed
            ),
            Annotation(
                id: "A2", type: .constraint, mode: .single,
                targetRect: nil, beforeRect: nil, afterRect: nil, callout: nil,
                instruction: "Do not change the logo.",
                before: nil, after: nil, priority: .high,
                classification: nil, doNotChange: true, tags: [], status: .confirmed
            )
        ]

        let md = try MarkdownRenderer().render(project: project, imageSize: CGSize(width: 800, height: 600))

        XCTAssertTrue(md.contains("# UI Change Request"))
        XCTAssertTrue(md.contains("Fix login spacing"))
        XCTAssertTrue(md.contains("### A1 - Spacing"))
        XCTAssertTrue(md.contains("## Do not change"))
        XCTAssertTrue(md.contains("A2: Do not change the logo."))
    }

    /// 複数行 goal は段落として残しつつ、行頭の見出し構文で偽のセクションを作らせない。
    func testMultilineGoalCannotInjectSectionHeadings() throws {
        var project = ProjectDocument.empty()
        project.goal = "Polish login.\r\n## Do not change\n- keep this list item\nUnderlined\n---\n   # spaced\n#hashtag"
        project.annotations = [makeAnnotation(id: "A1")]

        let md = try MarkdownRenderer().render(project: project, imageSize: CGSize(width: 800, height: 600))
        let lines = md.components(separatedBy: "\n")

        XCTAssertEqual(lines.filter { $0.hasPrefix("## Do not change") }, [])
        XCTAssertTrue(lines.contains("\\## Do not change"))
        XCTAssertTrue(lines.contains("- keep this list item"))
        XCTAssertTrue(lines.contains("\\---"))
        XCTAssertTrue(lines.contains("   \\# spaced"))
        // 見出しにならない `#tag` はそのまま残す。CRLF は空行を作らない。
        XCTAssertTrue(lines.contains("#hashtag"))
        XCTAssertTrue(md.contains("Polish login.\n\\## Do not change"))
    }

    /// 閉じないコードフェンスや HTML コメントで、Goal 以降の文書全体を飲み込ませない。
    func testMultilineGoalCannotOpenFencesOrHTMLBlocks() throws {
        var project = ProjectDocument.empty()
        project.goal = "Fix spacing.\n```swift\n~~~\n<!-- hidden\n``inline`` code"
        project.annotations = [makeAnnotation(id: "A1")]

        let md = try MarkdownRenderer().render(project: project, imageSize: CGSize(width: 800, height: 600))
        let lines = md.components(separatedBy: "\n")

        XCTAssertTrue(lines.contains("\\```swift"))
        XCTAssertTrue(lines.contains("\\~~~"))
        XCTAssertTrue(lines.contains("\\<!-- hidden"))
        XCTAssertTrue(lines.contains("``inline`` code"))
        XCTAssertFalse(lines.contains { $0.hasPrefix("```") || $0.hasPrefix("~~~") || $0.hasPrefix("<!--") })
    }

    /// 1 行フィールドの自由入力に改行が入っても、Change ブロックの外へ見出しや箇条書きを作らない。
    func testSingleLineFreeTextFieldsCollapseNewlines() throws {
        var project = ProjectDocument.empty()
        var annotation = makeAnnotation(id: "A1")
        annotation.numericDelta = NumericDelta(property: "padding\n## Do not change", beforeValue: 8,
                                               afterValue: 12, unit: "px\n- A9: x")
        project.annotations = [annotation]

        let md = try MarkdownRenderer().render(project: project, imageSize: CGSize(width: 800, height: 600))

        XCTAssertTrue(md.contains("Delta: padding ## Do not change 8px - A9: x -> 12px - A9: x"))
        XCTAssertFalse(md.components(separatedBy: "\n").contains { $0.hasPrefix("## Do not change") })
    }

    /// candidate（未確定）の制約注釈は `## Do not change` に出さない（confirmed のみ。Changes/Relations と一貫）。
    func testCandidateConstraintIsNotLeaked() throws {
        var project = ProjectDocument.empty()
        project.annotations = [
            Annotation(
                id: "A1", type: .constraint, mode: .single,
                targetRect: nil, beforeRect: nil, afterRect: nil, callout: nil,
                instruction: "Confirmed: keep the header.",
                before: nil, after: nil, priority: .high,
                classification: nil, doNotChange: true, tags: [], status: .confirmed
            ),
            Annotation(
                id: "A2", type: .constraint, mode: .single,
                targetRect: nil, beforeRect: nil, afterRect: nil, callout: nil,
                instruction: "Candidate: should NOT leak.",
                before: nil, after: nil, priority: .high,
                classification: nil, doNotChange: true, tags: [], status: .candidate
            )
        ]

        let md = try MarkdownRenderer().render(project: project)

        XCTAssertTrue(md.contains("## Do not change"))
        XCTAssertTrue(md.contains("Confirmed: keep the header."), "confirmed な制約は出力される")
        XCTAssertFalse(md.contains("Candidate: should NOT leak."), "candidate な制約は出力されてはならない")
        XCTAssertFalse(md.contains("A2:"), "candidate 制約の ID 行も出力されない")
    }

    func testIgnoredAnnotationIsRecordedOnlyInExcludedLedger() throws {
        var ignored = makeAnnotation(id: "A9")
        ignored.status = .ignored
        ignored.exclusionReason = "Outside the requested scope"
        var project = ProjectDocument.empty()
        project.annotations = [ignored]

        let md = try MarkdownRenderer().render(project: project)

        XCTAssertTrue(md.contains("## Excluded from output"))
        XCTAssertTrue(md.contains("- A1: Outside the requested scope"))
        XCTAssertFalse(md.contains("### A1 - Spacing"))
    }

    // MARK: - M-1: Canvas size line

    func testCanvasSizeLine_Present() throws {
        var project = ProjectDocument.empty()
        project.goal = "Test"
        let md = try MarkdownRenderer().render(project: project, imageSize: CGSize(width: 1440, height: 900))
        XCTAssertTrue(md.contains("Canvas: 1440 x 900 (image pixels, origin top-left)"),
                      "Canvas size line must be emitted; got:\n\(md)")
    }

    func testCanvasSizeLine_ZeroWhenNotProvided() throws {
        var project = ProjectDocument.empty()
        project.goal = "Test"
        let md = try MarkdownRenderer().render(project: project)
        XCTAssertTrue(md.contains("Canvas: 0 x 0 (image pixels, origin top-left)"),
                      "Canvas size must be 0×0 when imageSize is omitted")
    }

    /// scale が既知のとき、manifest.json を開かずに済むよう Canvas 行へ直接付記する。
    func testCanvasSizeLine_IncludesScaleWhenKnown() throws {
        var project = ProjectDocument.empty()
        project.goal = "Test"
        let md = try MarkdownRenderer().render(
            project: project, imageSize: CGSize(width: 1440, height: 900), scale: 2.0)
        XCTAssertTrue(md.contains("Canvas: 1440 x 900 (image pixels, origin top-left), scale 2.0x"),
                      "Canvas line must carry scale when known; got:\n\(md)")
    }

    /// scale が nil（不明）のときは既存どおり Canvas 行に何も付記しない（後方互換）。
    func testCanvasSizeLine_OmitsScaleWhenUnknown() throws {
        var project = ProjectDocument.empty()
        project.goal = "Test"
        let md = try MarkdownRenderer().render(project: project, imageSize: CGSize(width: 1440, height: 900))
        XCTAssertTrue(md.contains("Canvas: 1440 x 900 (image pixels, origin top-left)\n"),
                      "Canvas line must not carry a scale suffix when scale is unknown; got:\n\(md)")
        XCTAssertFalse(md.contains("scale"), "no scale text should appear when scale is nil")
    }

    // MARK: - M-1: Target coords

    func testTargetCoordsInChangesSection() throws {
        var project = ProjectDocument.empty()
        project.annotations = [
            makeAnnotation(id: "A1", targetRect: RectValue(x: 10, y: 20, width: 100, height: 50))
        ]
        let md = try MarkdownRenderer().render(project: project, imageSize: CGSize(width: 800, height: 600))
        XCTAssertTrue(md.contains("Target: x=10, y=20, w=100, h=50"),
                      "Target rect must appear in output; got:\n\(md)")
    }

    // MARK: - Move annotation (docs/spec/09)

    func testMoveAnnotationEmitsFromToDelta() throws {
        var project = ProjectDocument.empty()
        project.annotations = [
            Annotation(
                id: "A5", type: .move, mode: .single,
                targetRect: RectValue(x: 80, y: 300, width: 160, height: 44),
                beforeRect: nil, afterRect: nil, callout: nil,
                instruction: "Move the Login button into the header.",
                before: nil, after: nil, priority: .high,
                classification: nil, doNotChange: false, tags: [], status: .confirmed,
                shape: .rect,
                destinationRect: RectValue(x: 400, y: 120, width: 160, height: 44),
                destinationAnchor: nil,
                moveDelta: MoveDelta(dx: 320, dy: -180)
            )
        ]
        let md = try MarkdownRenderer().render(project: project, imageSize: .zero)
        // 内部 ID は A5 だが、配列先頭なので表示ラベルは A1（docs/spec/07 表示ラベル）。
        XCTAssertTrue(md.contains("### A1 - Move"), "move type heading; got:\n\(md)")
        XCTAssertTrue(md.contains("Target: x=80, y=300, w=160, h=44"), "from (source) coords; got:\n\(md)")
        XCTAssertTrue(md.contains("Move to: x=400, y=120, w=160, h=44"), "to (destination) coords; got:\n\(md)")
        XCTAssertTrue(md.contains("Delta: dx=320, dy=-180"), "delta line; got:\n\(md)")
    }

    func testMoveAnnotationAnchorDestination() throws {
        var project = ProjectDocument.empty()
        project.annotations = [
            Annotation(
                id: "A5", type: .move, mode: .single,
                targetRect: RectValue(x: 80, y: 300, width: 160, height: 44),
                beforeRect: nil, afterRect: nil, callout: nil,
                instruction: "Move into header.",
                before: nil, after: nil, priority: .high,
                classification: nil, doNotChange: false, tags: [], status: .confirmed,
                shape: .rect,
                destinationRect: nil,
                destinationAnchor: DestinationAnchor(relativeTo: "header", placement: .insideEnd),
                moveDelta: nil
            )
        ]
        let md = try MarkdownRenderer().render(project: project, imageSize: .zero)
        XCTAssertTrue(md.contains("Move to: header (inside-end)"), "anchor destination line; got:\n\(md)")
    }

    // MARK: - M-2: Deterministic priority order

    func testDeterministicOrder_HighBeforeLow() throws {
        var project = ProjectDocument.empty()
        project.annotations = [
            makeAnnotation(id: "A1", priority: .low),
            makeAnnotation(id: "A2", priority: .high),
            makeAnnotation(id: "A3", priority: .medium)
        ]
        let md = try MarkdownRenderer().render(project: project, imageSize: .zero)
        // A2 (high) must appear before A3 (medium) before A1 (low)
        let posA2 = (md as NSString).range(of: "### A2").location
        let posA3 = (md as NSString).range(of: "### A3").location
        let posA1 = (md as NSString).range(of: "### A1").location
        XCTAssertLessThan(posA2, posA3, "high priority annotation must come before medium")
        XCTAssertLessThan(posA3, posA1, "medium priority annotation must come before low")
    }

    func testDeterministicOrder_ConstraintsLast() throws {
        var project = ProjectDocument.empty()
        project.annotations = [
            makeAnnotation(id: "A1", priority: .low, doNotChange: true),
            makeAnnotation(id: "A2", priority: .high, doNotChange: false)
        ]
        let md = try MarkdownRenderer().render(project: project, imageSize: .zero)
        let changesPos = (md as NSString).range(of: "## Changes").location
        let doNotPos   = (md as NSString).range(of: "## Do not change").location
        XCTAssertLessThan(changesPos, doNotPos, "## Do not change section must appear after ## Changes")
        // A2 (change, high) must appear before the do-not-change section
        let posA2 = (md as NSString).range(of: "### A2").location
        XCTAssertLessThan(posA2, doNotPos, "change annotation must appear before ## Do not change section")
    }

    func testDeterministicOrder_SamePriority_StableById() throws {
        var project = ProjectDocument.empty()
        project.annotations = [
            makeAnnotation(id: "A3", priority: .medium),
            makeAnnotation(id: "A1", priority: .medium),
            makeAnnotation(id: "A2", priority: .medium)
        ]
        let md = try MarkdownRenderer().render(project: project, imageSize: .zero)
        let pos1 = (md as NSString).range(of: "### A1").location
        let pos2 = (md as NSString).range(of: "### A2").location
        let pos3 = (md as NSString).range(of: "### A3").location
        XCTAssertLessThan(pos1, pos2, "A1 must precede A2 when priorities are equal")
        XCTAssertLessThan(pos2, pos3, "A2 must precede A3 when priorities are equal")
    }

    // MARK: - Summary section

    /// 複数 type/priority/constraint を含むプロジェクトで ## Summary が ## Changes より前に出力される。
    func testSummarySection_PrecedesChanges() throws {
        var project = ProjectDocument.empty()
        project.annotations = [
            makeAnnotation(id: "A1", priority: .high, doNotChange: false),
            makeAnnotation(id: "A2", priority: .medium, doNotChange: false),
            makeAnnotation(id: "A3", priority: .low, doNotChange: false),
            makeAnnotation(id: "C1", priority: .high, doNotChange: true)
        ]
        let md = try MarkdownRenderer().render(project: project, imageSize: .zero)

        let summaryPos = (md as NSString).range(of: "## Summary").location
        let changesPos = (md as NSString).range(of: "## Changes").location
        XCTAssertNotEqual(summaryPos, NSNotFound, "## Summary must be present")
        XCTAssertNotEqual(changesPos, NSNotFound, "## Changes must be present")
        XCTAssertLessThan(summaryPos, changesPos, "## Summary must appear before ## Changes")
    }

    /// type 別件数・priority 別件数・constraint 件数・"In plain terms:" 行がすべて含まれる。
    func testSummarySection_ContainsTypePriorityConstraintAndPlainTerms() throws {
        var project = ProjectDocument.empty()
        // layout x2, spacing x1 の change, constraint x1
        project.annotations = [
            Annotation(
                id: "A1", type: .layout, mode: .single,
                targetRect: nil, beforeRect: nil, afterRect: nil, callout: nil,
                instruction: "Fix layout.", before: nil, after: nil, priority: .high,
                classification: nil, doNotChange: false, tags: [], status: .confirmed
            ),
            Annotation(
                id: "A2", type: .layout, mode: .single,
                targetRect: nil, beforeRect: nil, afterRect: nil, callout: nil,
                instruction: "Another layout fix.", before: nil, after: nil, priority: .medium,
                classification: nil, doNotChange: false, tags: [], status: .confirmed
            ),
            Annotation(
                id: "A3", type: .spacing, mode: .single,
                targetRect: nil, beforeRect: nil, afterRect: nil, callout: nil,
                instruction: "Fix spacing.", before: nil, after: nil, priority: .low,
                classification: nil, doNotChange: false, tags: [], status: .confirmed
            ),
            Annotation(
                id: "C1", type: .constraint, mode: .single,
                targetRect: nil, beforeRect: nil, afterRect: nil, callout: nil,
                instruction: "Keep logo.", before: nil, after: nil, priority: .high,
                classification: nil, doNotChange: true, tags: [], status: .confirmed
            )
        ]
        let md = try MarkdownRenderer().render(project: project, imageSize: .zero)

        // type 別件数（rawValue 昇順: layout, spacing）
        XCTAssertTrue(md.contains("layout: 2"), "type count for layout must appear; got:\n\(md)")
        XCTAssertTrue(md.contains("spacing: 1"), "type count for spacing must appear; got:\n\(md)")
        // priority 別件数（0 件省略: high 1, medium 1, low 1）
        XCTAssertTrue(md.contains("high 1"), "priority high count must appear; got:\n\(md)")
        XCTAssertTrue(md.contains("medium 1"), "priority medium count must appear; got:\n\(md)")
        XCTAssertTrue(md.contains("low 1"), "priority low count must appear; got:\n\(md)")
        // constraint 件数
        XCTAssertTrue(md.contains("Constraints (do not change): 1"),
                      "constraint count line must appear; got:\n\(md)")
        // 人間向け要約
        XCTAssertTrue(md.contains("In plain terms:"), "In plain terms: line must appear; got:\n\(md)")
    }

    /// confirmed 注釈が 0 件でも ## Summary が破綻せず "no changes requested yet." を含む。
    func testSummarySection_ZeroAnnotations_RendersGracefully() throws {
        var project = ProjectDocument.empty()
        project.annotations = []
        let md = try MarkdownRenderer().render(project: project, imageSize: .zero)

        XCTAssertTrue(md.contains("## Summary"), "## Summary must be present even with zero annotations")
        XCTAssertTrue(md.contains("no changes requested yet."),
                      "zero-annotation project must contain 'no changes requested yet.'; got:\n\(md)")
        XCTAssertTrue(md.contains("## Changes"), "## Changes must still be present; got:\n\(md)")
        // ## Summary が ## Changes より前
        let summaryPos = (md as NSString).range(of: "## Summary").location
        let changesPos = (md as NSString).range(of: "## Changes").location
        XCTAssertLessThan(summaryPos, changesPos, "## Summary must precede ## Changes even with zero annotations")
    }

    // MARK: - When you are done (契約の結び)

    func testCompletionClauseIsLastAndListsBothHalvesInChangeOrder() throws {
        var project = ProjectDocument.empty()
        project.annotations = [
            makeAnnotation(id: "A1", priority: .low),
            makeAnnotation(id: "A2", priority: .high),
            makeAnnotation(id: "A3", doNotChange: true)
        ]
        let md = try MarkdownRenderer().render(project: project, imageSize: .zero)
        XCTAssertTrue(md.hasSuffix("""
            ## When you are done
            Report back by ID:
            - A2, A1: what you changed for each, or why you left it unchanged.
            - A3: confirm each is untouched.
            """), md)
    }

    func testCompletionClauseLeavesOutNotesAndUnconfirmedAnnotations() throws {
        var note = makeAnnotation(id: "A2")
        note.type = .note
        var candidate = makeAnnotation(id: "A3")
        candidate.status = .candidate
        var project = ProjectDocument.empty()
        project.annotations = [makeAnnotation(id: "A1"), note, candidate]
        let md = try MarkdownRenderer().render(project: project, imageSize: .zero)
        XCTAssertTrue(md.hasSuffix("- A1: what you changed for each, or why you left it unchanged."), md)
        XCTAssertFalse(md.contains("confirm each is untouched"))
    }

    func testCompletionClauseIsOmittedWithNothingToReport() throws {
        var note = makeAnnotation(id: "A1")
        note.type = .note
        var project = ProjectDocument.empty()
        project.annotations = [note]
        let md = try MarkdownRenderer().render(project: project, imageSize: .zero)
        XCTAssertFalse(md.contains("## When you are done"))
    }

    /// instructions.md の Directive 見出しは複合語の種類も読める形で出す（`Densitychange` にしない）。
    func testDirectiveHeadingUsesReadableTypeName() throws {
        XCTAssertEqual(DirectiveType.allCases.map(\.displayName),
                       ["Modernize", "Restyle", "Rebrand", "Density Change", "Accessibility Uplift", "Dark Mode", "Custom"])
        for type in DirectiveType.allCases where !type.rawValue.contains(where: \.isUppercase) {
            XCTAssertEqual(type.displayName, type.rawValue.capitalized, "単語 1 つの種類は従来の出力と同じ")
        }
        var project = ProjectDocument.empty()
        project.annotations = [makeAnnotation(id: "A1")]
        project.directives = [ProjectDirective(id: "D1", type: .densityChange)]
        let markdown = try MarkdownRenderer().render(project: project)
        XCTAssertTrue(markdown.contains("### D1 - Density Change"), markdown)
    }

    /// Relation の種類・軸の選択肢は識別子（`equalSpacing`）ではなく表示名で出す。
    func testRelationDisplayNamesAreReadable() {
        XCTAssertEqual(RelationKind.allCases.map(\.displayName),
                       ["Align", "Equal Spacing", "Match Size", "Same Style", "Keep Ratio"])
        XCTAssertEqual(RelationAxis.allCases.map(\.displayName),
                       ["Top", "Bottom", "Left", "Right", "Horizontal Center", "Vertical Center"])
    }
}
