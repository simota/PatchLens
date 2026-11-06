import XCTest
import CoreGraphics
@testable import PatchLens

/// 画面上の文字（`visibleText`）の正規化・読み順・マスク除外・保存・出力（docs/spec/07, 09）。
final class VisibleTextTests: XCTestCase {

    private func annotation(id: String = "A1", doNotChange: Bool = false, visibleText: [String]?) -> Annotation {
        Annotation(
            id: id, type: doNotChange ? .constraint : .copy, mode: .single,
            targetRect: RectValue(x: 10, y: 20, width: 100, height: 30),
            beforeRect: nil, afterRect: nil, callout: nil,
            instruction: doNotChange ? "Keep the footer link." : "Change the label.",
            before: nil, after: nil, priority: .medium,
            classification: nil, doNotChange: doNotChange, tags: [], status: .confirmed,
            visibleText: visibleText
        )
    }

    private func line(_ text: String, x: CGFloat, y: CGFloat, w: CGFloat = 40, h: CGFloat = 10, confidence: Double = 0.9) -> VisibleText.RecognizedLine {
        VisibleText.RecognizedLine(text: text, rect: RectValue(x: x, y: y, width: w, height: h), confidence: confidence)
    }

    // MARK: Normalization

    func testNormalizationTrimsCollapsesControlCharactersAndDropsEmptyAndDuplicateLines() {
        XCTAssertEqual(VisibleText.normalized(["  Sign in ", "", "\t", "Forgot\npassword?", "Sign in"]),
                       ["Sign in", "Forgot password?"])
        XCTAssertNil(VisibleText.normalized(["   ", "\n"]))
        XCTAssertNil(VisibleText.normalized([]))
        XCTAssertNil(VisibleText.normalized(nil))
    }

    func testNormalizationKeepsTextExactlyIncludingCaseAndPunctuation() {
        XCTAssertEqual(VisibleText.normalized(["ログイン", "Sign IN!", "$9.99/mo"]), ["ログイン", "Sign IN!", "$9.99/mo"])
    }

    func testNormalizationCapsLineCountAndCodePointLengthWithoutSplittingGraphemes() {
        let many = (1...30).map { "Line \($0)" }
        XCTAssertEqual(VisibleText.normalized(many)?.count, VisibleText.maxLines)

        // 結合文字（e + U+0301）は 2 コードポイント。上限ちょうどで書記素を壊さない。
        let combining = String(repeating: "e\u{301}", count: 150)
        let capped = VisibleText.normalized([combining])!.first!
        XCTAssertLessThanOrEqual(capped.unicodeScalars.count, VisibleText.maxLineLength)
        XCTAssertEqual(capped.unicodeScalars.count % 2, 0)
    }

    func testEditorTextRoundTrip() {
        XCTAssertEqual(VisibleText.lines(fromEditorText: "Sign in\n\n  Help  \r\n"), ["Sign in", "Help"])
        XCTAssertEqual(VisibleText.editorText(["Sign in", "Help"]), "Sign in\nHelp")
        XCTAssertEqual(VisibleText.editorText(nil), "")
    }

    // MARK: Recognized lines

    func testRecognizedLinesAreOrderedTopToBottomThenLeftToRightWithinABand() {
        let lines = [
            line("Cancel", x: 120, y: 52),
            line("Title", x: 10, y: 0),
            line("OK", x: 10, y: 50),
            line("Footer", x: 0, y: 100),
        ]
        XCTAssertEqual(VisibleText.lines(from: lines, excluding: []), ["Title", "OK", "Cancel", "Footer"])
    }

    func testLinesTouchingAMaskAreDroppedEvenIfReadable() {
        let lines = [line("jane@example.com", x: 10, y: 10), line("Email", x: 10, y: 40)]
        let mask = RectValue(x: 45, y: 15, width: 100, height: 5)
        XCTAssertEqual(VisibleText.lines(from: lines, excluding: [mask]), ["Email"])
        // マスクに接するだけ（重ならない）なら残す。
        let adjacent = RectValue(x: 50, y: 0, width: 10, height: 10)
        XCTAssertEqual(VisibleText.lines(from: [line("A", x: 10, y: 10)], excluding: [adjacent]), ["A"])
    }

    func testLowConfidenceAndDegenerateLinesAreDropped() {
        let lines = [line("noise", x: 0, y: 0, confidence: 0.1), line("zero", x: 0, y: 20, w: 0), line("Save", x: 0, y: 40)]
        XCTAssertEqual(VisibleText.lines(from: lines, excluding: []), ["Save"])
        XCTAssertNil(VisibleText.lines(from: [line("noise", x: 0, y: 0, confidence: 0.1)], excluding: []))
    }

    // MARK: Persistence

    func testCodableRoundTripAndOmittedKeyWhenEmpty() throws {
        let data = try JSONEncoder().encode(annotation(visibleText: ["Sign in"]))
        XCTAssertEqual(try JSONDecoder().decode(Annotation.self, from: data).visibleText, ["Sign in"])

        let empty = try JSONEncoder().encode(annotation(visibleText: ["  "]))
        let object = try JSONSerialization.jsonObject(with: empty) as! [String: Any]
        XCTAssertNil(object["visibleText"], "blank text must not create a key, so older files stay byte-identical")
    }

    func testDecodingNormalizesHandEditedValues() throws {
        let json = """
        {"id":"A1","type":"copy","mode":"single","instruction":"x","priority":"low","visibleText":[" Sign in ",""," "]}
        """
        XCTAssertEqual(try JSONDecoder().decode(Annotation.self, from: Data(json.utf8)).visibleText, ["Sign in"])
        let blank = """
        {"id":"A1","type":"copy","mode":"single","instruction":"x","priority":"low","visibleText":[]}
        """
        XCTAssertNil(try JSONDecoder().decode(Annotation.self, from: Data(blank.utf8)).visibleText)
    }

    // MARK: Output

    func testAnnotationsJSONIncludesVisibleTextOnlyWhenPresent() throws {
        var project = ProjectDocument.empty()
        project.annotations = [annotation(id: "A1", visibleText: ["Sign in", "Forgot password?"]),
                               annotation(id: "A2", visibleText: nil)]
        project.annotationSeq = 2
        let data = try JSONRenderer().render(project: project, imageSize: CGSize(width: 200, height: 100))
        let payload = try JSONSerialization.jsonObject(with: data) as! [String: Any]
        let annotations = payload["annotations"] as! [[String: Any]]
        XCTAssertEqual(annotations[0]["visibleText"] as? [String], ["Sign in", "Forgot password?"])
        XCTAssertNil(annotations[1]["visibleText"])
    }

    func testInstructionsMarkdownListsVisibleTextAsCodeSpansForChangesAndProtectedAreas() throws {
        var project = ProjectDocument.empty()
        project.annotations = [annotation(id: "A1", visibleText: ["Sign in", "Use `npm`"]),
                               annotation(id: "A2", doNotChange: true, visibleText: ["Terms"])]
        project.annotationSeq = 2
        let md = try MarkdownRenderer().render(project: project, imageSize: CGSize(width: 200, height: 100))
        XCTAssertTrue(md.contains("Visible text: `Sign in`, `` Use `npm` ``"), md)
        XCTAssertTrue(md.contains("- A2: Keep the footer link.\n  - Visible text: `Terms`"), md)
    }

    func testInstructionsMarkdownIsUnchangedWithoutVisibleText() throws {
        var project = ProjectDocument.empty()
        project.annotations = [annotation(id: "A1", visibleText: nil)]
        project.annotationSeq = 1
        let md = try MarkdownRenderer().render(project: project, imageSize: CGSize(width: 200, height: 100))
        XCTAssertFalse(md.contains("Visible text"))
    }

    func testHumanSummaryListsVisibleText() throws {
        var project = ProjectDocument.empty()
        project.annotations = [annotation(id: "A1", visibleText: ["ログイン"])]
        project.annotationSeq = 1
        let summary = try HumanSummaryRenderer().render(project: project)
        XCTAssertTrue(summary.contains("- 画面上の文字：`ログイン`"), summary)
    }

    func testCodeSpanUsesALongerFenceThanAnyBacktickRun() {
        XCTAssertEqual(MarkdownRenderer.codeSpan("Sign in"), "`Sign in`")
        XCTAssertEqual(MarkdownRenderer.codeSpan("a``b"), "```a``b```")
        XCTAssertEqual(MarkdownRenderer.codeSpan("`x"), "`` `x ``")
    }

    func testChangeSearchMatchesVisibleText() {
        var filter = AnnotationListFilter()
        filter.query = "forgot"
        XCTAssertTrue(filter.matches(annotation(visibleText: ["Forgot password?"]), displayLabel: "A1"))
        XCTAssertFalse(filter.matches(annotation(visibleText: nil), displayLabel: "A1"))
    }

    // MARK: Reading target

    private func asset(_ id: String, _ role: ImageAsset.Role, variant: String? = nil) -> ImageAsset {
        ImageAsset(id: id, role: role, path: "/tmp/\(id).png", width: 400, height: 300, scale: 2,
                   alignmentOffset: nil, variant: variant.map { VariantRef(key: $0, label: $0.uppercased()) })
    }

    func testReadingTargetUsesTheImageThatShowsTheCurrentScreen() {
        var single = ProjectDocument.empty()
        single.images = [asset("current", .source)]
        let a = annotation(visibleText: nil)
        XCTAssertEqual(VisibleText.readingTarget(for: a, in: single)?.asset.id, "current")
        XCTAssertEqual(VisibleText.readingTarget(for: a, in: single)?.rect, a.targetRect)

        var pair = ProjectDocument.empty()
        pair.mode = .beforeAfter
        pair.images = [asset("before", .before), asset("after", .after)]
        var both = a
        both.targetRect = nil
        both.beforeRect = RectValue(x: 1, y: 2, width: 30, height: 10)
        both.afterRect = RectValue(x: 5, y: 6, width: 30, height: 10)
        XCTAssertEqual(VisibleText.readingTarget(for: both, in: pair)?.asset.id, "before")
        var afterOnly = both
        afterOnly.beforeRect = nil
        XCTAssertEqual(VisibleText.readingTarget(for: afterOnly, in: pair)?.asset.id, "after")

        var variants = ProjectDocument.empty()
        variants.mode = .variants
        variants.images = [asset("web", .source, variant: "web"), asset("app", .source, variant: "app")]
        var multi = a
        multi.targetRect = nil
        multi.variantRects = [VariantRect(variantKey: "missing", rect: RectValue(x: 0, y: 0, width: 9, height: 9), callout: nil),
                              VariantRect(variantKey: "app", rect: RectValue(x: 0, y: 0, width: 9, height: 9), callout: nil)]
        XCTAssertEqual(VisibleText.readingTarget(for: multi, in: variants)?.asset.id, "app")
    }

    func testReadingTargetIsNilWithoutAnImageOrAreaOrForDegenerateAreas() {
        let a = annotation(visibleText: nil)
        XCTAssertNil(VisibleText.readingTarget(for: a, in: ProjectDocument.empty()))
        var project = ProjectDocument.empty()
        project.images = [asset("current", .source)]
        var tiny = a
        tiny.targetRect = RectValue(x: 0, y: 0, width: 0.5, height: 10)
        XCTAssertNil(VisibleText.readingTarget(for: tiny, in: project))
        tiny.targetRect = nil
        XCTAssertNil(VisibleText.readingTarget(for: tiny, in: project))
    }

    func testClampedPixelRectStaysInsideTheImage() {
        XCTAssertEqual(VisibleText.clampedPixelRect(RectValue(x: -5.5, y: 10.2, width: 20, height: 5.1), imageWidth: 100, imageHeight: 50),
                       RectValue(x: 0, y: 10, width: 15, height: 6))
        XCTAssertEqual(VisibleText.clampedPixelRect(RectValue(x: 90, y: 40, width: 50, height: 50), imageWidth: 100, imageHeight: 50),
                       RectValue(x: 90, y: 40, width: 10, height: 10))
        XCTAssertNil(VisibleText.clampedPixelRect(RectValue(x: 200, y: 0, width: 10, height: 10), imageWidth: 100, imageHeight: 50))
        XCTAssertNil(VisibleText.clampedPixelRect(RectValue(x: 0, y: 0, width: 10, height: 10), imageWidth: 0, imageHeight: 50))
    }
}
