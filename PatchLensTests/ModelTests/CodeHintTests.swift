import XCTest
import CoreGraphics
@testable import PatchLens

/// コード上の手がかり（`codeHints`）の正規化・入力の解釈・保存・出力・検索（docs/spec/07, 09）。
final class CodeHintTests: XCTestCase {

    private func annotation(id: String = "A1", doNotChange: Bool = false, codeHints: [CodeHint]?) -> Annotation {
        Annotation(
            id: id, type: doNotChange ? .constraint : .copy, mode: .single,
            targetRect: RectValue(x: 10, y: 20, width: 100, height: 30),
            beforeRect: nil, afterRect: nil, callout: nil,
            instruction: doNotChange ? "Keep the footer link." : "Change the label.",
            before: nil, after: nil, priority: .medium,
            classification: nil, doNotChange: doNotChange, tags: [], status: .confirmed,
            codeHints: codeHints
        )
    }

    private func hint(_ kind: CodeHint.Kind, _ value: String) -> CodeHint { CodeHint(kind: kind, value: value) }

    // MARK: Normalization

    func testNormalizationTrimsCollapsesControlCharactersAndDropsEmptyAndDuplicates() {
        XCTAssertEqual(
            CodeHints.normalized([
                hint(.file, "  src/Login.tsx "), hint(.selector, ""), hint(.component, "\t"),
                hint(.selector, "ul\n li"), hint(.file, "src/Login.tsx"),
                // 同じ値でも種類が違えば別の手がかりとして残す。
                hint(.component, "src/Login.tsx"),
            ]),
            [hint(.file, "src/Login.tsx"), hint(.selector, "ul li"), hint(.component, "src/Login.tsx")]
        )
        XCTAssertNil(CodeHints.normalized([hint(.file, "   ")]))
        XCTAssertNil(CodeHints.normalized([]))
        XCTAssertNil(CodeHints.normalized(nil))
    }

    func testNormalizationKeepsValuesExactly() {
        let values = [hint(.selector, "[data-testid=\"Submit\"] > .Btn--Primary"), hint(.file, "App/ログイン/View.swift:42")]
        XCTAssertEqual(CodeHints.normalized(values), values)
    }

    func testNormalizationCapsCountAndCodePointLengthWithoutSplittingGraphemes() {
        let many = (1...30).map { hint(.file, "src/File\($0).ts") }
        XCTAssertEqual(CodeHints.normalized(many)?.count, CodeHints.maxCount)
        XCTAssertEqual(CodeHints.normalized(many)?.first, hint(.file, "src/File1.ts"))

        // 結合文字（e + U+0301）は 2 コードポイント。上限の手前で書記素を壊さずに切る。
        let combining = String(repeating: "e\u{301}", count: 200)
        let capped = CodeHints.normalized([hint(.component, combining)])!.first!.value
        XCTAssertLessThanOrEqual(capped.unicodeScalars.count, CodeHints.maxValueLength)
        XCTAssertEqual(capped.unicodeScalars.count % 2, 0)
    }

    // MARK: Editor text

    func testEditorLinesWithExplicitKindSplitOnlyAtTheFirstColon() {
        XCTAssertEqual(CodeHints.hint(fromEditorLine: "file: src/a.tsx:42"), hint(.file, "src/a.tsx:42"))
        XCTAssertEqual(CodeHints.hint(fromEditorLine: "Selector : a:hover"), hint(.selector, "a:hover"))
        XCTAssertEqual(CodeHints.hint(fromEditorLine: "COMPONENT:LoginForm"), hint(.component, "LoginForm"))
        XCTAssertEqual(CodeHints.hint(fromEditorLine: "route: https://example.test/login"),
                       hint(.route, "https://example.test/login"))
        // 種類だけの行は入力途中。空の手がかりを作らない。
        XCTAssertNil(CodeHints.hint(fromEditorLine: "file:"))
        XCTAssertNil(CodeHints.hint(fromEditorLine: "   "))
    }

    func testEditorLinesWithoutKindAreInferred() {
        let cases: [(String, CodeHint.Kind)] = [
            ("src/components/LoginForm.tsx", .file),
            ("src/components/LoginForm.tsx:42:7", .file),
            ("Sources/App/LoginView.swift#L10", .file),
            ("C:\\app\\Views\\Login.cshtml", .file),
            ("src/components/Login", .file),
            ("LoginForm.tsx", .file),
            ("styles.css:12", .file),
            ("/settings/profile", .route),
            ("https://example.test/login?next=/home", .route),
            ("myapp://settings", .route),
            ("LoginForm", .component),
            ("Settings.ProfileView", .component),
            ("ログインボタン", .component),
            (".btn-primary", .selector),
            ("#submit", .selector),
            ("[data-testid=\"submit\"]", .selector),
            ("form > button.primary", .selector),
            ("a:hover", .selector),
            ("primary button", .selector),
        ]
        for (line, kind) in cases {
            XCTAssertEqual(CodeHints.hint(fromEditorLine: line), hint(kind, line), line)
        }
    }

    func testAnUnknownPrefixIsKeptAsPartOfTheValue() {
        // `note` は種類ではないので、行全体を値として扱う（値の一部を黙って捨てない）。
        XCTAssertEqual(CodeHints.hint(fromEditorLine: "note: see header"), hint(.selector, "note: see header"))
    }

    func testEditorTextRoundTripIsCanonical() {
        let hints = CodeHints.hints(fromEditorText: "src/Login.tsx\n\n  selector: .btn  \r\nLoginForm\nfile:\n")
        XCTAssertEqual(hints, [hint(.file, "src/Login.tsx"), hint(.selector, ".btn"), hint(.component, "LoginForm")])
        let text = CodeHints.editorText(hints)
        XCTAssertEqual(text, "file: src/Login.tsx\nselector: .btn\ncomponent: LoginForm")
        XCTAssertEqual(CodeHints.hints(fromEditorText: text), hints, "canonical text must parse back to the same hints")
        XCTAssertEqual(CodeHints.editorText(nil), "")
        XCTAssertNil(CodeHints.hints(fromEditorText: " \n "))
    }

    func testAMaximumLengthValueSurvivesTheEditorRoundTrip() {
        // 上限は接頭辞を外した値に適用する。`selector: ` の 10 文字分だけ値が切られてはいけない。
        let long = String(repeating: "a", count: CodeHints.maxValueLength)
        let hints = [hint(.selector, long), hint(.file, "src/" + String(repeating: "b", count: CodeHints.maxValueLength - 4))]
        XCTAssertEqual(CodeHints.normalized(hints), hints)
        XCTAssertEqual(CodeHints.hints(fromEditorText: CodeHints.editorText(hints)), hints)
        // 上限を超える値は、接頭辞の有無にかかわらず同じ長さで切る。
        let over = String(repeating: "c", count: CodeHints.maxValueLength + 5)
        XCTAssertEqual(CodeHints.hint(fromEditorLine: "selector: " + over)?.value.count, CodeHints.maxValueLength)
        XCTAssertEqual(CodeHints.hint(fromEditorLine: over)?.value.count, CodeHints.maxValueLength)
    }

    func testAValueThatLooksLikeAKindPrefixSurvivesTheRoundTrip() {
        let hints = [hint(.selector, "route: x"), hint(.component, "file")]
        XCTAssertEqual(CodeHints.hints(fromEditorText: CodeHints.editorText(hints)), hints)
    }

    // MARK: Persistence

    func testAnnotationCodableRoundTripAndOmittedKeyWhenEmpty() throws {
        let hints = [hint(.file, "src/Login.tsx"), hint(.selector, ".btn")]
        let data = try JSONEncoder().encode(annotation(codeHints: hints))
        XCTAssertEqual(try JSONDecoder().decode(Annotation.self, from: data).codeHints, hints)

        let empty = try JSONEncoder().encode(annotation(codeHints: [hint(.file, "  ")]))
        let object = try JSONSerialization.jsonObject(with: empty) as! [String: Any]
        XCTAssertNil(object["codeHints"], "blank hints must not create a key, so older files stay byte-identical")
    }

    func testDecodingNormalizesHandEditedValuesAndRejectsUnknownKinds() throws {
        let json = """
        {"id":"A1","type":"copy","mode":"single","instruction":"x","priority":"low",
         "codeHints":[{"kind":"file","value":" src/a.ts "},{"kind":"selector","value":""}]}
        """
        XCTAssertEqual(try JSONDecoder().decode(Annotation.self, from: Data(json.utf8)).codeHints, [hint(.file, "src/a.ts")])
        let unknown = """
        {"id":"A1","type":"copy","mode":"single","instruction":"x","priority":"low",
         "codeHints":[{"kind":"database","value":"users"}]}
        """
        XCTAssertThrowsError(try JSONDecoder().decode(Annotation.self, from: Data(unknown.utf8)))
    }

    func testProjectCodableRoundTripAndOmittedKeyWhenEmpty() throws {
        var project = ProjectDocument.empty()
        let without = try JSONEncoder().encode(project)
        XCTAssertNil((try JSONSerialization.jsonObject(with: without) as! [String: Any])["codeHints"])

        project.codeHints = [hint(.route, "/login")]
        let data = try JSONEncoder().encode(project)
        XCTAssertEqual(try JSONDecoder().decode(ProjectDocument.self, from: data).codeHints, [hint(.route, "/login")])
    }

    func testProjectsSavedBeforeCodeHintsStillOpen() throws {
        var object = try JSONSerialization.jsonObject(with: JSONEncoder().encode(ProjectDocument.empty())) as! [String: Any]
        object["codeHints"] = nil
        let data = try JSONSerialization.data(withJSONObject: object)
        XCTAssertNil(try JSONDecoder().decode(ProjectDocument.self, from: data).codeHints)
    }

    // MARK: Output

    private func project(_ annotations: [Annotation], screenHints: [CodeHint]? = nil) -> ProjectDocument {
        var project = ProjectDocument.empty()
        project.annotations = annotations
        project.annotationSeq = annotations.count
        project.codeHints = screenHints
        return project
    }

    func testAnnotationsJSONIncludesCodeHintsOnlyWhenPresent() throws {
        let document = project(
            [annotation(id: "A1", codeHints: [hint(.file, "src/Login.tsx"), hint(.selector, ".btn")]),
             annotation(id: "A2", codeHints: nil)],
            screenHints: [hint(.route, "/login")]
        )
        let data = try JSONRenderer().render(project: document, imageSize: CGSize(width: 200, height: 100))
        let payload = try JSONSerialization.jsonObject(with: data) as! [String: Any]
        XCTAssertEqual(payload["codeHints"] as? [[String: String]], [["kind": "route", "value": "/login"]])
        let annotations = payload["annotations"] as! [[String: Any]]
        XCTAssertEqual(annotations[0]["codeHints"] as? [[String: String]],
                       [["kind": "file", "value": "src/Login.tsx"], ["kind": "selector", "value": ".btn"]])
        XCTAssertNil(annotations[1]["codeHints"])
    }

    func testOutputsAreByteIdenticalWithoutCodeHints() throws {
        let plain = project([annotation(id: "A1", codeHints: nil), annotation(id: "A2", doNotChange: true, codeHints: nil)])
        var blank = plain
        blank.codeHints = []
        blank.annotations[0].codeHints = []
        let size = CGSize(width: 200, height: 100)
        let json = try JSONRenderer().render(project: plain, imageSize: size)
        XCTAssertEqual(try JSONRenderer().render(project: blank, imageSize: size), json)
        XCTAssertNil((try JSONSerialization.jsonObject(with: json) as! [String: Any])["codeHints"])
        let markdown = try MarkdownRenderer().render(project: plain, imageSize: size)
        XCTAssertEqual(try MarkdownRenderer().render(project: blank, imageSize: size), markdown)
        XCTAssertFalse(markdown.contains("Code hints"))
        XCTAssertFalse(try HumanSummaryRenderer().render(project: plain).contains("コード上の手がかり"))
    }

    func testInstructionsMarkdownListsCodeHintsForScreenChangesAndProtectedAreas() throws {
        let document = project(
            [annotation(id: "A1", codeHints: [hint(.file, "src/Login.tsx:42"), hint(.selector, "a[title=`x`]")]),
             annotation(id: "A2", doNotChange: true, codeHints: [hint(.component, "FooterLinks")])],
            screenHints: [hint(.route, "/login"), hint(.file, "app/login/page.tsx")]
        )
        let md = try MarkdownRenderer().render(project: document, imageSize: CGSize(width: 200, height: 100), scale: 2)
        XCTAssertTrue(md.contains("""
        Canvas: 200 x 100 (image pixels, origin top-left), scale 2.0x
        Code hints (screen): route `/login`, file `app/login/page.tsx`

        """), md)
        XCTAssertTrue(md.contains("Code hints: file `src/Login.tsx:42`, selector ``a[title=`x`]``\nPriority: Medium"), md)
        XCTAssertTrue(md.contains("- A2: Keep the footer link.\n  - Code hints: component `FooterLinks`"), md)
    }

    func testCodeHintsFollowVisibleTextInAChange() throws {
        var change = annotation(id: "A1", codeHints: [hint(.component, "LoginForm")])
        change.visibleText = ["Sign in"]
        let md = try MarkdownRenderer().render(project: project([change]), imageSize: CGSize(width: 200, height: 100))
        XCTAssertTrue(md.contains("Visible text: `Sign in`\nCode hints: component `LoginForm`"), md)
    }

    func testCodeHintValuesCannotStartANewMarkdownBlock() throws {
        // 値は 1 行のコードスパンに入るため、見出しやフェンスとして解釈されない。
        let document = project([annotation(id: "A1", codeHints: [hint(.selector, "x\n## Injected\n```")])])
        let md = try MarkdownRenderer().render(project: document, imageSize: CGSize(width: 200, height: 100))
        XCTAssertTrue(md.contains("Code hints: selector ```` x ## Injected ``` ````"), md)
        XCTAssertFalse(md.contains("\n## Injected"))
    }

    func testHumanSummaryListsCodeHintsWithJapaneseKindLabels() throws {
        let document = project(
            [annotation(id: "A1", codeHints: [hint(.file, "src/Login.tsx"), hint(.selector, ".btn")]),
             annotation(id: "A2", doNotChange: true, codeHints: [hint(.component, "FooterLinks")])],
            screenHints: [hint(.route, "/login")]
        )
        let summary = try HumanSummaryRenderer().render(project: document)
        XCTAssertTrue(summary.contains("コード上の手がかり（画面全体）: 経路 `/login`"), summary)
        XCTAssertTrue(summary.contains("- コード上の手がかり：ファイル `src/Login.tsx`、セレクタ `.btn`"), summary)
        XCTAssertTrue(summary.contains("  - コード上の手がかり：コンポーネント `FooterLinks`"), summary)
    }

    // MARK: Search and reuse

    func testChangeSearchMatchesCodeHintValues() {
        var filter = AnnotationListFilter()
        filter.query = "loginform"
        XCTAssertTrue(filter.matches(annotation(codeHints: [hint(.file, "src/LoginForm.tsx")]), displayLabel: "A1"))
        XCTAssertFalse(filter.matches(annotation(codeHints: nil), displayLabel: "A1"))
    }

    func testCopiedChangesCarryCodeHintsAndDescribeThemAsText() throws {
        let source = annotation(id: "A1", codeHints: [hint(.file, "src/Login.tsx"), hint(.selector, ".btn")])
        let clip = AnnotationClipboard.Clip(
            formatVersion: AnnotationClipboard.formatVersion, sourceProjectID: UUID(), sourceMode: .single,
            panels: [AnnotationClipboard.Panel(key: "target", label: nil, width: 200, height: 100)],
            annotations: [source], relations: []
        )
        let decoded = try AnnotationClipboard.decode(try AnnotationClipboard.encode(clip))
        XCTAssertEqual(decoded.annotations.first?.codeHints, source.codeHints)
        XCTAssertEqual(AnnotationClipboard.plainText(of: clip, labels: ["A1": "A1"]),
                       "A1 (Copy): Change the label. — code hints: file src/Login.tsx, selector .btn")
    }

    func testDuplicatedChangesKeepCodeHints() {
        let source = annotation(id: "A1", codeHints: [hint(.component, "LoginForm")])
        let copy = AnnotationBatchEditor.duplicate(source, newID: "A2", imageSize: { _ in CGSize(width: 200, height: 100) })
        XCTAssertEqual(copy.codeHints, [hint(.component, "LoginForm")])
    }

    // MARK: Diagnostics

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
