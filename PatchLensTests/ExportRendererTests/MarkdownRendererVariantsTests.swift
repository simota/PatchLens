import XCTest
import CoreGraphics
@testable import PatchLens

/// MarkdownRenderer の variants モード出力テスト（docs/spec/16 Change List 出力）。
final class MarkdownRendererVariantsTests: XCTestCase {

    // MARK: - Helpers

    private func makeVariantsProject(annotations: [Annotation]) -> ProjectDocument {
        var project = ProjectDocument.empty()
        project.mode = .variants
        project.goal = "CTA alignment across platforms"
        project.images = [
            ImageAsset(id: "web", role: .source, path: "images/web.png",
                       width: 1440, height: 900, scale: 2.0, alignmentOffset: nil,
                       variant: VariantRef(key: "web", label: "Web")),
            ImageAsset(id: "app", role: .source, path: "images/app.png",
                       width: 390, height: 844, scale: 3.0, alignmentOffset: nil,
                       variant: VariantRef(key: "app", label: "App"))
        ]
        project.annotations = annotations
        return project
    }

    private func makeVariantAnnotation(
        id: String,
        instruction: String = "Fix the button.",
        variantInstructions: [VariantInstruction]? = nil,
        doNotChange: Bool = false,
        status: AnnotationStatus = .confirmed
    ) -> Annotation {
        Annotation(
            id: id, type: .layout, mode: .variants,
            targetRect: nil, beforeRect: nil, afterRect: nil, callout: nil,
            instruction: instruction,
            before: nil, after: nil, priority: .high,
            classification: nil, doNotChange: doNotChange, tags: [], status: status,
            variantRects: [
                VariantRect(variantKey: "web", rect: RectValue(x: 100, y: 100, width: 200, height: 50)),
                VariantRect(variantKey: "app", rect: RectValue(x: 32, y: 200, width: 326, height: 56))
            ],
            variantInstructions: variantInstructions
        )
    }

    // MARK: - Applies to: ラベル出力

    /// variants モードで "Applies to:" に variant ラベルが含まれること。
    func testVariants_AppliesToLabel() throws {
        let project = makeVariantsProject(annotations: [makeVariantAnnotation(id: "A1")])
        let md = try MarkdownRenderer().render(project: project)
        XCTAssertTrue(md.contains("Applies to: Web, App"),
                      "variants mode must emit 'Applies to:' with variant labels; got:\n\(md)")
    }

    /// variantInstructions がある場合のみ版別箇条書きが出力されること。
    func testVariants_PerVariantBulletPoints_EmittedWhenPresent() throws {
        let ann = makeVariantAnnotation(
            id: "A1",
            variantInstructions: [
                VariantInstruction(variantKey: "web", instruction: "Full-width within the 720px column."),
                VariantInstruction(variantKey: "app", instruction: "Full-bleed with 16px side margins.")
            ]
        )
        let project = makeVariantsProject(annotations: [ann])
        let md = try MarkdownRenderer().render(project: project)
        XCTAssertTrue(md.contains("- Web: Full-width within the 720px column."),
                      "per-variant instruction for Web must be emitted; got:\n\(md)")
        XCTAssertTrue(md.contains("- App: Full-bleed with 16px side margins."),
                      "per-variant instruction for App must be emitted; got:\n\(md)")
    }

    /// variant ラベルはユーザー入力で箇条書きの先頭に来るため、行頭のブロック構文をエスケープする。
    /// `- # Web: …` は項目内の見出しに、`- <!-- …` は以降を HTML コメントにしてしまう。
    func testVariants_PerVariantBulletLabel_EscapesBlockSyntax() throws {
        let ann = makeVariantAnnotation(
            id: "A1",
            variantInstructions: [
                VariantInstruction(variantKey: "web", instruction: "Full-width."),
                VariantInstruction(variantKey: "app", instruction: "Full-bleed.")
            ]
        )
        var project = makeVariantsProject(annotations: [ann])
        project.images[0].variant?.label = "# Web"
        project.images[1].variant?.label = "<!-- App"
        let md = try MarkdownRenderer().render(project: project)
        XCTAssertTrue(md.contains("- \\# Web: Full-width."), "got:\n\(md)")
        XCTAssertTrue(md.contains("- \\<!-- App: Full-bleed."), "got:\n\(md)")
    }

    /// variantInstructions が nil の場合は版別箇条書きが出力されないこと。
    func testVariants_NoBulletPoints_WhenNoVariantInstructions() throws {
        let project = makeVariantsProject(annotations: [makeVariantAnnotation(id: "A1")])
        let md = try MarkdownRenderer().render(project: project)
        XCTAssertFalse(md.contains("- Web:"), "no bullet points when variantInstructions is nil; got:\n\(md)")
        XCTAssertFalse(md.contains("- App:"), "no bullet points when variantInstructions is nil; got:\n\(md)")
    }

    /// variants モードで版ごとの Rect 座標行が出力されること。
    func testVariants_PerVariantRectCoords() throws {
        let project = makeVariantsProject(annotations: [makeVariantAnnotation(id: "A1")])
        let md = try MarkdownRenderer().render(project: project)
        XCTAssertTrue(md.contains("Rect (Web):"),
                      "variant rect coords for Web must be emitted; got:\n\(md)")
        XCTAssertTrue(md.contains("Rect (App):"),
                      "variant rect coords for App must be emitted; got:\n\(md)")
    }

    /// single モードの出力は variants 分岐追加後も変化しないこと（リグレッション確認）。
    func testSingleMode_NotAffectedByVariantsBranch() throws {
        var project = ProjectDocument.empty()
        project.mode = .single
        project.annotations = [
            Annotation(
                id: "A1", type: .spacing, mode: .single,
                targetRect: RectValue(x: 10, y: 20, width: 100, height: 50),
                beforeRect: nil, afterRect: nil, callout: nil,
                instruction: "Move button down.",
                before: nil, after: nil, priority: .high,
                classification: nil, doNotChange: false, tags: [], status: .confirmed
            )
        ]
        let md = try MarkdownRenderer().render(project: project, imageSize: CGSize(width: 800, height: 600))
        XCTAssertTrue(md.contains("Target: x=10, y=20, w=100, h=50"),
                      "single mode must still emit Target coords; got:\n\(md)")
        XCTAssertFalse(md.contains("Applies to:"),
                       "single mode must not emit 'Applies to:'; got:\n\(md)")
    }

    // MARK: - Do not change の版別指示

    /// 優先順位 `variantInstructions[key]` > `instruction` は constraint にも効く（docs/spec/16）。
    /// annotated.png / annotations.json に載る版別の不変指示を instructions.md でも落とさない。
    func testVariants_ConstraintOverridesAreListedUnderDoNotChange() throws {
        let constraint = makeVariantAnnotation(
            id: "A1",
            instruction: "Do not change this area.",
            variantInstructions: [VariantInstruction(variantKey: "app", instruction: "Keep the logo at 48px.")],
            doNotChange: true
        )
        let project = makeVariantsProject(annotations: [constraint])
        let lines = try MarkdownRenderer().render(project: project).components(separatedBy: "\n")
        guard let heading = lines.firstIndex(of: "## Do not change") else {
            return XCTFail("missing Do not change section:\n\(lines.joined(separator: "\n"))")
        }
        XCTAssertEqual(lines[heading + 1], "- A1: Do not change this area.")
        XCTAssertEqual(lines[heading + 2], "  - App: Keep the logo at 48px.")
    }

    /// variants 以外のモードでは、残っている版別指示を Do not change にも出さない（Changes と同じ規則）。
    func testNonVariantsMode_ConstraintOverridesAreOmitted() throws {
        let constraint = makeVariantAnnotation(
            id: "A1",
            instruction: "Do not change this area.",
            variantInstructions: [VariantInstruction(variantKey: "app", instruction: "Keep the logo at 48px.")],
            doNotChange: true
        )
        var project = makeVariantsProject(annotations: [constraint])
        project.mode = .single
        let md = try MarkdownRenderer().render(project: project)
        XCTAssertFalse(md.contains("Keep the logo at 48px."), md)
    }
}
