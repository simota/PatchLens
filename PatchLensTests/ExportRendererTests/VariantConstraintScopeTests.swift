import XCTest
import CoreGraphics
@testable import PatchLens

/// variant の不変領域を、版別の指示文がない場合も両方のテキスト成果物で特定できることを確認する。
final class VariantConstraintScopeTests: XCTestCase {
    private let fixedDate = Date(timeIntervalSince1970: 1_750_000_000)

    private func makeProject() -> ProjectDocument {
        var project = ProjectDocument.empty(mode: .variants)
        project.images = [
            ImageAsset(id: "web", role: .source, path: "images/web.png", width: 1440, height: 900,
                       scale: 2, alignmentOffset: nil, variant: VariantRef(key: "web", label: "Web 版")),
            ImageAsset(id: "app", role: .source, path: "images/app.png", width: 390, height: 844,
                       scale: 3, alignmentOffset: nil, variant: VariantRef(key: "app", label: "App 版"))
        ]
        project.annotations = [Annotation(
            id: "A12", type: .constraint, mode: .variants,
            targetRect: nil, beforeRect: nil, afterRect: nil, callout: nil,
            instruction: "ロゴを変更しない", before: nil, after: nil, priority: .high,
            classification: nil, doNotChange: true, tags: [], status: .confirmed,
            constraintReason: .brandLock,
            variantRects: [
                VariantRect(variantKey: "web", rect: RectValue(x: 10, y: 20, width: 100, height: 40)),
                VariantRect(variantKey: "app", rect: RectValue(x: 30, y: 60, width: 80, height: 24))
            ]
        )]
        return project
    }

    func testCommonConstraintIncludesAllVariantScopesInBothOutputs() throws {
        let project = makeProject()
        let agent = try MarkdownRenderer().render(project: project)
        let human = try HumanSummaryRenderer().render(project: project, now: fixedDate)

        for expected in [
            "- A1: ロゴを変更しない (reason: brand-lock)",
            "  - Applies to: Web 版, App 版",
            "  - Rect (Web 版): x=10, y=20, w=100, h=40",
            "  - Rect (App 版): x=30, y=60, w=80, h=24"
        ] { XCTAssertTrue(agent.contains(expected), agent) }
        for expected in [
            "- **ロゴを変更しない**（A1）：ブランド要件",
            "  - 対象版：Web 版, App 版", "  <details><summary>座標</summary>",
            "  - Web 版：x=10, y=20, 幅 100, 高さ 40 (Image Coordinate)",
            "  - App 版：x=30, y=60, 幅 80, 高さ 24 (Image Coordinate)"
        ] { XCTAssertTrue(human.contains(expected), human) }
        XCTAssertFalse(agent.contains("- A12:"), "生存注釈は既存の表示番号 A1 を使う")
        XCTAssertFalse(human.contains("（A12）"))
    }

    func testPartialOverrideKeepsExistingLinesBeforeAddingTheFullScope() throws {
        var project = makeProject()
        project.annotations[0].variantInstructions = [VariantInstruction(variantKey: "app", instruction: "48pxを維持する")]
        let agent = try MarkdownRenderer().render(project: project)
        let human = try HumanSummaryRenderer().render(project: project, now: fixedDate)

        XCTAssertTrue(agent.contains("- A1: ロゴを変更しない (reason: brand-lock)\n  - App 版: 48pxを維持する\n  - Applies to: Web 版, App 版"), agent)
        XCTAssertTrue(human.contains("- **ロゴを変更しない**（A1）：ブランド要件\n  - App 版：48pxを維持する\n  - 対象版：Web 版, App 版"), human)
    }

    func testSingleAndBeforeAfterOutputsIgnoreStaleVariantScope() throws {
        for mode in [ProjectMode.single, .beforeAfter] {
            var project = makeProject()
            project.mode = mode
            project.annotations[0].mode = mode
            project.annotations[0].variantInstructions = [VariantInstruction(variantKey: "app", instruction: "48pxを維持する")]
            var withoutStaleVariants = project
            withoutStaleVariants.annotations[0].variantRects = nil
            withoutStaleVariants.annotations[0].variantInstructions = nil

            XCTAssertEqual(try MarkdownRenderer().render(project: project),
                           try MarkdownRenderer().render(project: withoutStaleVariants))
            XCTAssertEqual(try HumanSummaryRenderer().render(project: project, now: fixedDate),
                           try HumanSummaryRenderer().render(project: withoutStaleVariants, now: fixedDate))
        }
    }

    func testUnconfirmedConstraintsDoNotCreateProtectedScopes() throws {
        for status in [AnnotationStatus.candidate, .ignored] {
            var project = makeProject()
            project.annotations[0].status = status
            project.annotations[0].exclusionReason = status == .ignored ? "今回は対象外" : nil
            let agent = try MarkdownRenderer().render(project: project)
            let human = try HumanSummaryRenderer().render(project: project, now: fixedDate)
            XCTAssertFalse(agent.contains("## Do not change"), agent)
            XCTAssertFalse(agent.contains("  - Rect ("), agent)
            XCTAssertFalse(human.contains("## 変更しない範囲"), human)
            XCTAssertFalse(human.contains("  - 対象版："), human)
        }
    }

    func testUnknownVariantLabelsFallBackToKeysAndNormalizeAllNewlines() throws {
        var project = makeProject()
        project.images[0].variant?.label = "Web\r## Injected"
        project.annotations[0].variantRects?[1].variantKey = "missing\u{2028}## Missing"
        let agent = try MarkdownRenderer().render(project: project)
        let human = try HumanSummaryRenderer().render(project: project, now: fixedDate)
        XCTAssertTrue(agent.contains("  - Applies to: Web ## Injected, missing ## Missing"), agent)
        XCTAssertTrue(agent.contains("  - Rect (missing ## Missing): x=30, y=60, w=80, h=24"), agent)
        XCTAssertTrue(human.contains("  - 対象版：Web ## Injected, missing ## Missing"), human)
        for output in [agent, human] {
            XCTAssertFalse(output.contains("\r"))
            XCTAssertFalse(output.contains("\u{2028}"))
            XCTAssertFalse(output.contains("\n## Injected"))
            XCTAssertFalse(output.contains("\n## Missing"))
        }
    }

    func testEmptyVariantRectsDoNotInventAnAppliesToScope() throws {
        var project = makeProject()
        project.annotations[0].variantRects = []
        project.annotations[0].variantInstructions = [VariantInstruction(variantKey: "app", instruction: "48pxを維持する")]
        let agent = try MarkdownRenderer().render(project: project)
        let human = try HumanSummaryRenderer().render(project: project, now: fixedDate)
        XCTAssertFalse(agent.contains("Applies to:"), agent)
        XCTAssertFalse(human.contains("対象版："), human)
        XCTAssertFalse(human.contains("<details>"), human)
        XCTAssertTrue(agent.contains("## Do not change"), "共通の保護指示は残す")
        XCTAssertTrue(human.contains("## 変更しない範囲"))
    }

    func testHumanCoordinateListEscapesBlockSyntaxInVariantLabels() throws {
        var project = makeProject()
        project.images[0].variant?.label = "# Web"
        project.images[1].variant?.label = "<!-- App"
        let human = try HumanSummaryRenderer().render(project: project, now: fixedDate)
        XCTAssertTrue(human.contains("  - \\# Web：x=10, y=20, 幅 100, 高さ 40 (Image Coordinate)"), human)
        XCTAssertTrue(human.contains("  - &lt;!-- App：x=30, y=60, 幅 80, 高さ 24 (Image Coordinate)"), human)
    }

    func testNewScopeFieldsDoNotInterpretHTMLInVariantLabels() throws {
        var project = makeProject()
        project.images[0].variant?.label = "</details><script>&"
        project.images[1].variant?.label = "<em>App</em>"
        let agent = try MarkdownRenderer().render(project: project)
        let human = try HumanSummaryRenderer().render(project: project, now: fixedDate)
        for output in [agent, human] {
            XCTAssertFalse(output.contains("<script>"), output)
            XCTAssertFalse(output.contains("<em>App</em>"), output)
            XCTAssertTrue(output.contains("&lt;/details&gt;&lt;script&gt;&amp;"), output)
            XCTAssertTrue(output.contains("&lt;em&gt;App&lt;/em&gt;"), output)
        }
        XCTAssertEqual(human.components(separatedBy: "</details>").count - 1, 1)
    }

    func testConstraintGeometryUsesPixelRoundingWithoutChangingTheJSONValues() throws {
        var project = makeProject()
        project.annotations[0].variantRects?[0].rect = RectValue(x: 10.5, y: 20.25, width: 100.75, height: 40.5)
        let agent = try MarkdownRenderer().render(project: project)
        let human = try HumanSummaryRenderer().render(project: project, now: fixedDate)
        XCTAssertTrue(agent.contains("Rect (Web 版): x=11, y=20, w=101, h=41"))
        XCTAssertTrue(human.contains("Web 版：x=11, y=20, 幅 101, 高さ 41"))
        let data = try JSONRenderer().render(project: project)
        let payload = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        let annotations = try XCTUnwrap(payload["annotations"] as? [[String: Any]])
        let variants = try XCTUnwrap(annotations.first?["variantRects"] as? [[String: Any]])
        let rect = try XCTUnwrap(variants.first?["rect"] as? [String: Any])
        XCTAssertEqual(rect["x"] as? Double, 10.5)
        XCTAssertEqual(rect["width"] as? Double, 100.75)
    }
}
