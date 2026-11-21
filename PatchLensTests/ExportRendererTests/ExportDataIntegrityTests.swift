import XCTest
import CoreGraphics
@testable import PatchLens

/// 保存済みの構造化指示と、エージェント/レビュー用出力の情報一致を検証する。
final class ExportDataIntegrityTests: XCTestCase {
    private func annotation(id: String = "A9") -> Annotation {
        Annotation(id: id, type: .behavior, mode: .single,
                   targetRect: RectValue(x: 10, y: 20, width: 100, height: 40),
                   beforeRect: nil, afterRect: nil, callout: nil,
                   instruction: "Validate the form.", before: nil, after: nil,
                   priority: .high, classification: nil, doNotChange: false,
                   tags: [], status: .confirmed)
    }

    private func json(_ project: ProjectDocument) throws -> [String: Any] {
        let data = try JSONRenderer().render(project: project)
        return try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    func testBehaviorSpecSurvivesJSONAndBothMarkdownExports() throws {
        var project = ProjectDocument.empty()
        var change = annotation()
        change.behaviorSpec = BehaviorSpec(trigger: .submit, condition: "form invalid", action: "Show inline error")
        project.annotations = [change]

        let payload = try json(project)
        let changes = try XCTUnwrap(payload["annotations"] as? [[String: Any]])
        let behavior = try XCTUnwrap(changes.first?["behaviorSpec"] as? [String: Any])
        XCTAssertEqual(behavior["trigger"] as? String, "submit")
        XCTAssertEqual(behavior["condition"] as? String, "form invalid")
        XCTAssertEqual(behavior["action"] as? String, "Show inline error")
        let markdown = try MarkdownRenderer().render(project: project)
        XCTAssertTrue(markdown.contains("Trigger: submit"))
        XCTAssertTrue(markdown.contains("Condition: form invalid"))
        XCTAssertTrue(markdown.contains("Action: Show inline error"))
        let human = try HumanSummaryRenderer().render(project: project)
        XCTAssertTrue(human.contains("イベント：submit"))
        XCTAssertTrue(human.contains("条件：form invalid"))
        XCTAssertTrue(human.contains("動作：Show inline error"))
    }

    /// type を behavior から変えた後に残った behaviorSpec は、Inspector に表示されないため 3 出力とも書き出さない。
    func testBehaviorSpecLeftOnAnotherTypeIsNotExported() throws {
        var project = ProjectDocument.empty()
        var change = annotation()
        change.behaviorSpec = BehaviorSpec(trigger: .hover, condition: "signed out", action: "Show tooltip")
        change.type = .style
        project.annotations = [change]

        let payload = try json(project)
        let changes = try XCTUnwrap(payload["annotations"] as? [[String: Any]])
        XCTAssertNil(changes.first?["behaviorSpec"])
        let markdown = try MarkdownRenderer().render(project: project)
        XCTAssertFalse(markdown.contains("Trigger:"), markdown)
        XCTAssertFalse(markdown.contains("Action:"), markdown)
        let human = try HumanSummaryRenderer().render(project: project)
        XCTAssertFalse(human.contains("イベント："), human)
        XCTAssertFalse(human.contains("動作："), human)
    }

    /// move から type を変えた後に残った移動先も、Markdown / JSON と同じく human_summary.md へ書き出さない。
    func testDestinationLeftOnAnotherTypeIsNotExported() throws {
        var project = ProjectDocument.empty()
        var change = annotation()
        change.destinationRect = RectValue(x: 300, y: 40, width: 80, height: 30)
        change.type = .layout
        project.annotations = [change]

        let payload = try json(project)
        let changes = try XCTUnwrap(payload["annotations"] as? [[String: Any]])
        XCTAssertNil(changes.first?["destinationRect"])
        XCTAssertFalse(try MarkdownRenderer().render(project: project).contains("Move to:"))
        let human = try HumanSummaryRenderer().render(project: project)
        XCTAssertFalse(human.contains("移動先："), human)
    }

    func testAbsentBehaviorSpecKeepsOptionalFieldOmitted() throws {
        var project = ProjectDocument.empty()
        project.annotations = [annotation()]
        let payload = try json(project)
        let changes = try XCTUnwrap(payload["annotations"] as? [[String: Any]])
        XCTAssertNil(changes.first?["behaviorSpec"])
        XCTAssertFalse(try MarkdownRenderer().render(project: project).contains("Trigger:"))
    }

    func testDirectiveRegionNoteAndExclusionsMatchExportedLabels() throws {
        var project = ProjectDocument.empty()
        project.annotations = [annotation(id: "A9"), annotation(id: "A12")]
        project.directives = [ProjectDirective(
            id: "D1", type: .restyle,
            appliesTo: DirectiveScope(scope: .region,
                                      regionRect: RectValue(x: 1.5, y: 2.5, width: 300, height: 200),
                                      componentClass: nil),
            excludes: ["A12"], note: "Preserve the original hierarchy.")]
        let payload = try json(project)
        let directives = try XCTUnwrap(payload["directives"] as? [[String: Any]])
        let directive = try XCTUnwrap(directives.first)
        XCTAssertEqual(directive["appliesTo"] as? String, "region", "Keep the existing string contract")
        XCTAssertEqual((directive["regionRect"] as? [String: Any])?["x"] as? Double, 1.5)
        XCTAssertEqual(directive["excludes"] as? [String], ["A2"])
        XCTAssertEqual(directive["note"] as? String, "Preserve the original hierarchy.")
        let markdown = try MarkdownRenderer().render(project: project)
        XCTAssertTrue(markdown.contains("(except A2)"))
        XCTAssertFalse(markdown.contains("(except A12)"))
        XCTAssertTrue(markdown.contains("Note: Preserve the original hierarchy."))
    }

    func testDuplicateVariantKeysDoNotCrashMarkdownRendering() throws {
        var project = ProjectDocument.empty(mode: .variants)
        project.images = ["First", "Latest"].map {
            ImageAsset(id: $0, role: .source, path: "", width: 100, height: 100,
                       scale: 1, alignmentOffset: nil, variant: VariantRef(key: "web", label: $0))
        }
        var change = annotation()
        change.mode = .variants
        change.variantRects = [VariantRect(variantKey: "web", rect: RectValue(x: 0, y: 0, width: 20, height: 20))]
        project.annotations = [change]
        let markdown = try MarkdownRenderer().render(project: project)
        XCTAssertTrue(markdown.contains("Applies to: Latest"))
    }

    func testBehaviorLinesNormalizeAllNewlineCharacters() throws {
        var project = ProjectDocument.empty()
        var change = annotation()
        change.behaviorSpec = BehaviorSpec(trigger: .click, condition: nil, action: "show\rerror\u{2028}then stop")
        project.annotations = [change]
        let markdown = try MarkdownRenderer().render(project: project)
        XCTAssertTrue(markdown.contains("Action: show error then stop"))
    }

    func testLargeNumericDeltasDoNotTrapOrLoseTheirValues() throws {
        var project = ProjectDocument.empty()
        var change = annotation()
        change.numericDelta = NumericDelta(property: "duration", beforeValue: 1e100,
                                           afterValue: -1e100, unit: "ms")
        project.annotations = [change]

        let markdown = try MarkdownRenderer().render(project: project)
        let human = try HumanSummaryRenderer().render(project: project)
        for output in [markdown, human] {
            XCTAssertTrue(output.contains("1e+100ms"))
            XCTAssertTrue(output.contains("-1e+100ms"))
        }
    }

    func testReadmeListsOnlySuccessfulHumanReadableArtifacts() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        // ディレクトリを置いて PNG の書き込みだけを失敗させる。
        try FileManager.default.createDirectory(
            at: directory.appendingPathComponent("human_annotated.png"), withIntermediateDirectories: true)
        var config = ExportConfig.default
        config.outputWidth = 600
        config.includeHumanReadable = true
        let result = try await ExportRenderer().exportPackage(project: .empty(), config: config, to: directory)
        XCTAssertNotNil(result.humanReadableError)
        XCTAssertNotNil(result.humanSummaryPath)
        XCTAssertNil(result.humanAnnotatedImagePath)
        let readme = try String(contentsOf: result.readmePath, encoding: .utf8)
        XCTAssertTrue(readme.contains("human_summary.md"))
        XCTAssertFalse(readme.contains("human_annotated.png"))
    }

    /// 削除済み注釈の内部 ID（A2）は、繰り上がった生存注釈の表示ラベル（A3 → A2）と同じ書式になる。
    /// 繰り越し・ラウンド履歴が素通しすると、満たされた注釈を未達として指してしまう。
    func testDeletedResidualIDsDoNotCollideWithLiveDisplayLabels() throws {
        var project = ProjectDocument.empty()
        project.annotations = [annotation(id: "A1"), annotation(id: "A3")]
        project.verdicts = ["A1", "A3"].map {
            ConformanceVerdict(annotationID: $0, verdict: .satisfied, changedPixelRatio: 0, source: .auto)
        }
        project.round = 2
        project.roundHistory = [ConformanceRound(round: 1, verdicts: [], resolvedCount: 1, residualIDs: ["A2"])]

        let markdown = try MarkdownRenderer().render(project: project)
        XCTAssertTrue(markdown.contains("Carried over from the previous round: A2 (removed)."), markdown)
        let conformance = MarkdownRenderer().renderConformance(project: project)
        XCTAssertTrue(conformance.contains("- Residuals: A2 (removed)"), conformance)
        XCTAssertTrue(conformance.contains("\n## A2\n"), "生存注釈 A3 は表示ラベル A2 で出力する")
    }

    /// conformance.md の注釈別一覧は Violated Constraints・CLI と同じ numeric-aware 昇順にする。
    func testConformanceVerdictsUseNumericAnnotationOrder() throws {
        var project = ProjectDocument.empty()
        let ids = (1...11).map { "A\($0)" }
        project.annotations = ids.map { annotation(id: $0) }
        project.verdicts = ids.reversed().map {
            ConformanceVerdict(annotationID: $0, verdict: .violated, changedPixelRatio: 0.5, source: .auto)
        }
        project.round = 2
        project.roundHistory = [ConformanceRound(round: 1, verdicts: [], resolvedCount: 0,
                                                 residualIDs: ["A10", "A2"])]

        let conformance = MarkdownRenderer().renderConformance(project: project)
        let a2 = try XCTUnwrap(conformance.range(of: "\n## A2\n"))
        let a10 = try XCTUnwrap(conformance.range(of: "\n## A10\n"))
        XCTAssertLessThan(a2.lowerBound, a10.lowerBound, conformance)
        XCTAssertTrue(conformance.contains("- Residuals: A2, A10"), conformance)
        let markdown = try MarkdownRenderer().render(project: project)
        XCTAssertTrue(markdown.contains("Carried over from the previous round: A2, A10."), markdown)
    }

    /// 複製・並べ替えの後は、内部 ID の順と表示ラベル（配列順）の順が食い違う。conformance.md は
    /// 見出しに出す表示ラベルの昇順で並べる（`patchlens verify` の stdout と同じ順）。
    func testConformanceSectionsFollowDisplayLabelOrderAfterReorder() throws {
        var project = ProjectDocument.empty()
        // 配列順: 内部 ID A3（表示 A1）, A1（表示 A2）, A2（表示 A3）。
        var constraint = annotation(id: "A3")
        constraint.doNotChange = true
        var secondConstraint = annotation(id: "A1")
        secondConstraint.doNotChange = true
        project.annotations = [constraint, secondConstraint, annotation(id: "A2")]
        project.verdicts = ["A1", "A2", "A3", "A9"].map {
            ConformanceVerdict(annotationID: $0, verdict: .violated, changedPixelRatio: 0.5, source: .auto)
        }

        let conformance = MarkdownRenderer().renderConformance(project: project)
        let headings = conformance.components(separatedBy: "\n").filter { $0.hasPrefix("## A") }
        XCTAssertEqual(headings, ["## A1", "## A2", "## A3", "## A9 (removed)"], conformance)
        let constraintHeadings = conformance.components(separatedBy: "\n").filter { $0.hasPrefix("### A") }
        XCTAssertEqual(constraintHeadings, ["### A1", "### A2"], conformance)
    }

    /// instructions.md の Directive 見出しは複合語の種類も読める形で出す（`Densitychange` にしない）。
    func testDirectiveHeadingUsesReadableTypeName() throws {
        XCTAssertEqual(DirectiveType.allCases.map(\.displayName),
                       ["Modernize", "Restyle", "Rebrand", "Density Change", "Accessibility Uplift", "Dark Mode", "Custom"])
        for type in DirectiveType.allCases where !type.rawValue.contains(where: \.isUppercase) {
            XCTAssertEqual(type.displayName, type.rawValue.capitalized, "単語 1 つの種類は従来の出力と同じ")
        }
        var project = ProjectDocument.empty()
        project.annotations = [annotation(id: "A1")]
        project.directives = [ProjectDirective(id: "D1", type: .densityChange)]
        let markdown = try MarkdownRenderer().render(project: project)
        XCTAssertTrue(markdown.contains("### D1 - Density Change"), markdown)
    }

    /// Relation の種類・軸の選択肢は識別子（`equalSpacing`）ではなく表示名で出す。
    func testRelationDisplayNamesAreReadableAndUnique() {
        let kinds = RelationKind.allCases.map(\.displayName)
        XCTAssertEqual(kinds, ["Align", "Equal Spacing", "Match Size", "Same Style", "Keep Ratio"])
        let axes = RelationAxis.allCases.map(\.displayName)
        XCTAssertEqual(axes, ["Top", "Bottom", "Left", "Right", "Horizontal Center", "Vertical Center"])
    }

    /// 変更禁止のメモは「変更しない範囲」にだけ書く。「補足」へ重ねて出すと、サマリーの件数と合わない。
    func testHumanSummaryListsDoNotChangeNoteOnlyUnderConstraints() throws {
        var project = ProjectDocument.empty()
        var lockedNote = annotation(id: "A1")
        lockedNote.type = .note
        lockedNote.doNotChange = true
        lockedNote.instruction = "LOCKED-NOTE-BODY"
        var plainNote = annotation(id: "A2")
        plainNote.type = .note
        plainNote.instruction = "PLAIN-NOTE-BODY"
        project.annotations = [lockedNote, plainNote]

        let human = try HumanSummaryRenderer().render(project: project)
        XCTAssertEqual(human.components(separatedBy: "LOCKED-NOTE-BODY").count - 1, 1, human)
        XCTAssertEqual(human.components(separatedBy: "PLAIN-NOTE-BODY").count - 1, 1, human)
        XCTAssertTrue(human.contains("- 変更しない範囲: 1 件"), human)
    }

    /// human_summary.md の箇条書きへ埋め込む自由文の改行は、別項目や見出しを作らない。
    func testHumanSummaryKeepsMultilineTextInsideItsListItem() throws {
        var project = ProjectDocument.empty()
        var change = annotation(id: "A1")
        change.instruction = "Fix header\n- keep logo\u{2028}## Notes"
        change.before = "old\u{2028}value"
        change.after = "new\nvalue"
        change.behaviorSpec = BehaviorSpec(trigger: .click, condition: "a\nb", action: "c\rd")
        var constraint = annotation(id: "A2")
        constraint.doNotChange = true
        constraint.instruction = "Logo\n## Fake"
        var note = annotation(id: "A3")
        note.type = .note
        note.instruction = "Remember\n# Title"
        project.annotations = [change, constraint, note]

        let human = try HumanSummaryRenderer().render(project: project)
        for injected in ["\n- keep logo", "\n## Notes", "\n## Fake", "\n# Title"] {
            XCTAssertFalse(human.contains(injected), "改行で文書構造が変わる: \(injected)")
        }
        XCTAssertTrue(human.contains("- Fix header - keep logo ## Notes"), human)
        XCTAssertTrue(human.contains("現状：old value"))
        XCTAssertTrue(human.contains("目標：new value"))
        XCTAssertTrue(human.contains("条件：a b"))
        XCTAssertTrue(human.contains("動作：c d"))
        // 保護領域の見出しは 1 行目、本文は 2 行目以降だけ。2 行目は同じ項目の中に 1 行で残る。
        XCTAssertTrue(human.contains("**Logo**"), human)
        XCTAssertTrue(human.contains("：保護領域 — ## Fake"), human)
        XCTAssertTrue(human.contains("- Remember # Title"))
    }

    /// 貼り付けた CRLF / U+2028 を含むデザイン指示の項目も、instructions.md では 1 項目のまま出す。
    func testDirectiveListItemsNormalizeNewlines() throws {
        var project = ProjectDocument.empty()
        project.directives = [ProjectDirective(
            id: "D1", type: .modernize,
            doNot: ["Keep logo\r\nchange font"],
            acceptanceCriteria: ["Contrast ok\u{2028}done"]
        )]
        let markdown = try MarkdownRenderer().render(project: project)
        let lines = markdown.components(separatedBy: .newlines)
        XCTAssertTrue(lines.contains { $0.hasPrefix("- Keep logo") && $0.hasSuffix("change font") }, markdown)
        XCTAssertTrue(lines.contains { $0.hasPrefix("- Contrast ok") && $0.hasSuffix("done") }, markdown)
    }

    /// 箇条書き記号の直後に来る自由文は、行頭のブロック構文で項目を見出し・罫線・コードに変えない。
    /// `- ---` は罫線として描画され、項目の文言そのものが消える。
    func testListItemTextCannotOpenBlocks() throws {
        var project = ProjectDocument.empty()
        project.directives = [ProjectDirective(
            id: "D1", type: .modernize,
            doNot: ["---", "# Hero"],
            acceptanceCriteria: ["```", "<!-- hidden"]
        )]
        project.annotations = [Annotation(
            id: "A1", type: .copy, mode: .single,
            targetRect: RectValue(x: 0, y: 0, width: 10, height: 10),
            beforeRect: nil, afterRect: nil, callout: nil,
            instruction: "## Rename the button",
            before: nil, after: nil, priority: .medium,
            classification: nil, doNotChange: false, tags: [], status: .confirmed
        )]

        let markdownLines = try MarkdownRenderer().render(project: project).components(separatedBy: .newlines)
        for escaped in ["- \\---", "- \\# Hero", "- \\```", "- \\<!-- hidden"] {
            XCTAssertTrue(markdownLines.contains(escaped), escaped)
        }
        XCTAssertFalse(markdownLines.contains("- ---"))

        let humanLines = try HumanSummaryRenderer().render(project: project).components(separatedBy: .newlines)
        XCTAssertTrue(humanLines.contains("- \\## Rename the button"))
        XCTAssertFalse(humanLines.contains("- ## Rename the button"))
    }
}
