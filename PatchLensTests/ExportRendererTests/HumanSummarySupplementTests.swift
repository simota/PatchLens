import XCTest
import CoreGraphics
@testable import PatchLens

/// human_summary.md の補足が、全体方針・画像間の対応を落とさずレビュー担当者へ渡すことを確認する。
final class HumanSummarySupplementTests: XCTestCase {
    private let fixedDate = Date(timeIntervalSince1970: 1_750_000_000)
    private let referenceRect = RectValue(x: 10, y: 20, width: 120, height: 40)
    private let targetRect = RectValue(x: 30, y: 60, width: 80, height: 24)

    private func annotation(id: String, status: AnnotationStatus = .confirmed) -> Annotation {
        Annotation(id: id, type: .note, mode: .single,
                   targetRect: nil, beforeRect: nil, afterRect: nil, callout: nil,
                   instruction: "共有フロー", before: nil, after: nil, priority: .medium,
                   classification: nil, doNotChange: false, tags: [], status: status)
    }

    private func variantsProject() -> ProjectDocument {
        var project = ProjectDocument.empty(mode: .variants)
        project.images = [
            ImageAsset(id: "web", role: .source, path: "images/web.png", width: 1440, height: 900,
                       scale: 2, alignmentOffset: nil, variant: VariantRef(key: "web", label: "Web 版")),
            ImageAsset(id: "app", role: .source, path: "images/app.png", width: 390, height: 844,
                       scale: 3, alignmentOffset: nil, variant: VariantRef(key: "app", label: "App 版"))
        ]
        return project
    }

    private func correspondence(parity: ParityKind = .mismatch, instruction: String = "ボタンを揃える") -> Correspondence {
        Correspondence(
            id: "C7",
            reference: CorrespondenceEndpoint(imageRef: ImageRef(kind: .variant, value: "web"), rect: referenceRect),
            target: CorrespondenceEndpoint(imageRef: ImageRef(kind: .variant, value: "app"), rect: targetRect),
            parity: parity, instruction: instruction, priority: .high
        )
    }

    func testDirectiveOnlyContentKeepsAllStructuredFieldsAndExclusionIdentity() throws {
        var project = ProjectDocument.empty()
        // candidate は本文へ出力されないが、表示番号の割当てには含まれる。
        project.annotations = [annotation(id: "A9", status: .candidate), annotation(id: "A12", status: .candidate)]
        project.directives = [ProjectDirective(
            id: "D4", type: .restyle,
            referenceStyle: ReferenceStyle(named: .glassmorphism, referenceImageId: "reference-screen", note: "表面だけを参考にする"),
            tokenIntents: [TokenIntent(token: "radius", direction: "increase", target: "12px", scale: "large")],
            appliesTo: DirectiveScope(scope: .region, regionRect: referenceRect, componentClass: nil),
            excludes: ["A12", "A2"],
            doNot: ["ロゴを変更しない"], acceptanceCriteria: ["本文の可読性を保つ"],
            priority: .high, note: "既存の操作順序を保つ"
        )]

        let human = try HumanSummaryRenderer().render(project: project, now: fixedDate)
        for expected in [
            "## 補足", "### 全体のデザイン方針", "#### D4 — スタイル変更",
            "- 適用範囲：指定領域（x=10, y=20, 幅 120, 高さ 40 (Image Coordinate)）",
            "- 除外：A2, A2 (removed)",
            "- 参照スタイル：Glassmorphism", "- 参照画像：reference-screen",
            "- 参照の補足：表面だけを参考にする", "  - radius：increase → 12px（large）",
            "  - ロゴを変更しない", "  - 本文の可読性を保つ", "- 補足：既存の操作順序を保つ", "- 優先度：高",
            DesignStylePreset.glassmorphism.character,
            "radius=large", "- アクセシビリティ上の注意："
        ] {
            XCTAssertTrue(human.contains(expected), "Missing \(expected):\n\(human)")
        }
        XCTAssertFalse(human.contains("- 除外：A12"), "内部 ID で生存注釈を表示しない")
        XCTAssertFalse(human.contains("- 共有フロー"), "candidate の本文を補足へ出さない")
    }

    func testEveryDirectiveTypeHasAReadableHeading() throws {
        let cases: [(DirectiveType, String)] = [
            (.modernize, "モダン化"), (.restyle, "スタイル変更"), (.rebrand, "ブランド変更"),
            (.densityChange, "密度調整"), (.accessibilityUplift, "アクセシビリティ改善"),
            (.darkMode, "ダークモード"), (.custom, "カスタム")
        ]
        XCTAssertEqual(Set(cases.map { $0.0 }), Set(DirectiveType.allCases))
        for (type, label) in cases {
            var project = ProjectDocument.empty()
            project.directives = [ProjectDirective(id: "D1", type: type)]
            let human = try HumanSummaryRenderer().render(project: project, now: fixedDate)
            XCTAssertTrue(human.contains("#### D1 — \(label)"), human)
        }
    }

    func testDirectiveScopesRetainTheirMeaningWhenOptionalFieldsAreMissing() throws {
        let scopes: [(DirectiveScope, String)] = [
            (.wholeImage, "画像全体"),
            (DirectiveScope(scope: .region, regionRect: nil, componentClass: nil), "指定領域（座標未設定）"),
            (DirectiveScope(scope: .componentClass, regionRect: nil, componentClass: "all buttons"), "コンポーネント：all buttons"),
            (DirectiveScope(scope: .componentClass, regionRect: nil, componentClass: nil), "コンポーネント：未設定")
        ]
        for (scope, expected) in scopes {
            var project = ProjectDocument.empty()
            project.directives = [ProjectDirective(id: "D1", type: .custom, appliesTo: scope)]
            let human = try HumanSummaryRenderer().render(project: project, now: fixedDate)
            XCTAssertTrue(human.contains("- 適用範囲：\(expected)"), human)
        }
    }

    func testMinimalDirectiveDoesNotProduceEmptyOptionalSections() throws {
        var project = ProjectDocument.empty()
        project.directives = [ProjectDirective(id: "D1", type: .modernize)]

        let human = try HumanSummaryRenderer().render(project: project, now: fixedDate)
        XCTAssertTrue(human.contains("- 適用範囲：画像全体"))
        XCTAssertTrue(human.contains("- 優先度：中"))
        for absent in ["- 除外：", "- 参照スタイル：", "- 参照画像：", "- トークン変更：", "- 禁止事項：", "- 受入基準：", "- 補足："] {
            XCTAssertFalse(human.contains(absent), "Empty optional content: \(absent)")
        }
    }

    func testCorrespondenceOnlyContentKeepsAllParitiesAndBothCoordinateFrames() throws {
        let cases: [(ParityKind, String, String)] = [
            (.missing, "ない（MISSING）", "Web 版 にある要素を App 版 に追加する。"),
            (.mismatch, "不一致（MISMATCH）", "App 版 を Web 版 に合わせる。"),
            (.extra, "余分（EXTRA）", "Web 版 にない余分な要素を App 版 から取り除く。"),
            (.shouldMatch, "揃える（MATCH）", "App 版 と Web 版 を揃える。")
        ]
        XCTAssertEqual(Set(cases.map { $0.0 }), Set(ParityKind.allCases))
        for (parity, label, action) in cases {
            var project = variantsProject()
            project.correspondences = [correspondence(parity: parity)]

            let human = try HumanSummaryRenderer().render(project: project, now: fixedDate)
            for expected in [
                "## 補足", "### 画像間の対応", "#### C7 — \(label)",
                "- 基準 → 対象：Web 版 → App 版", "- 対応方針：\(action)",
                "- 補足：ボタンを揃える", "- 優先度：高",
                "- 基準（Web 版 / variant=web）：x=10, y=20, 幅 120, 高さ 40 (Image Coordinate)",
                "- 対象（App 版 / variant=app）：x=30, y=60, 幅 80, 高さ 24 (Image Coordinate)"
            ] {
                XCTAssertTrue(human.contains(expected), "Missing \(expected):\n\(human)")
            }
        }
    }

    func testCorrespondenceUsesRoleLabelsAndFallsBackToUnknownVariantKeys() throws {
        var project = ProjectDocument.empty(mode: .beforeAfter)
        var link = correspondence()
        link.reference.imageRef = ImageRef(kind: .role, value: "before")
        link.target.imageRef = ImageRef(kind: .role, value: "after")
        project.correspondences = [link]
        let roleOutput = try HumanSummaryRenderer().render(project: project, now: fixedDate)
        XCTAssertTrue(roleOutput.contains("- 基準 → 対象：Before → After"))
        XCTAssertTrue(roleOutput.contains("基準（Before / role=before）"))
        XCTAssertTrue(roleOutput.contains("対象（After / role=after）"))

        project = variantsProject()
        link.target.imageRef = ImageRef(kind: .variant, value: "unknown-panel")
        project.correspondences = [link]
        let fallback = try HumanSummaryRenderer().render(project: project, now: fixedDate)
        XCTAssertTrue(fallback.contains("- 基準 → 対象：Before → unknown-panel"))
        XCTAssertTrue(fallback.contains("対象（unknown-panel / variant=unknown-panel）"))
    }

    func testDuplicateDisplayLabelsStillIdentifyBothCorrespondenceEndpoints() throws {
        var project = variantsProject()
        project.images[0].variant?.label = "共通画面"
        project.images[1].variant?.label = "共通画面"
        project.correspondences = [correspondence()]

        let human = try HumanSummaryRenderer().render(project: project, now: fixedDate)
        XCTAssertTrue(human.contains("基準（共通画面 / variant=web）"))
        XCTAssertTrue(human.contains("対象（共通画面 / variant=app）"))
    }

    func testEmptyCorrespondenceDetailDoesNotProduceAnEmptyBullet() throws {
        var project = variantsProject()
        project.correspondences = [correspondence(instruction: " \n\t ")]
        let human = try HumanSummaryRenderer().render(project: project, now: fixedDate)
        XCTAssertTrue(human.contains("- 対応方針："), "構造化された指示は残す")
        XCTAssertFalse(human.contains("- 補足："), human)
    }

    func testSupplementFieldsNormalizeNewlinesAndKeepListBlockSyntaxAsText() throws {
        var project = variantsProject()
        project.images[0].variant?.label = "Web\r## Fake Web"
        project.images[1].variant?.label = "App\u{2028}## Fake App"
        var link = correspondence(instruction: "Button\n## Fake Detail")
        link.id = "C1\n## Fake ID"
        project.correspondences = [link]
        project.directives = [ProjectDirective(
            id: "D1\n## Fake Directive", type: .custom,
            referenceStyle: ReferenceStyle(named: nil, referenceImageId: "image\n## Fake Image", note: "hint\r## Fake Reference"),
            tokenIntents: [TokenIntent(token: "# token", direction: "set\n## Fake Direction", target: "24px\u{2028}## Fake Target", scale: "large\n## Fake Scale")],
            appliesTo: DirectiveScope(scope: .componentClass, regionRect: nil, componentClass: "buttons\r## Fake Scope"),
            doNot: ["# Fake Do Not", "```", "<!-- hidden", "Keep\n## Fake Item"],
            acceptanceCriteria: ["---", "### Fake Acceptance"],
            note: "note\u{2028}## Fake Note"
        )]

        let human = try HumanSummaryRenderer().render(project: project, now: fixedDate)
        let lines = human.components(separatedBy: "\n")
        XCTAssertFalse(lines.contains { $0.hasPrefix("## Fake") }, human)
        XCTAssertFalse(human.contains("\r"))
        XCTAssertFalse(human.contains("\u{2028}"))
        for expected in ["  - \\# Fake Do Not", "  - \\```", "  - &lt;!-- hidden", "  - \\---", "  - \\### Fake Acceptance", "  - Keep ## Fake Item"] {
            XCTAssertTrue(lines.contains(expected), "Missing escaped list item \(expected):\n\(human)")
        }
        XCTAssertTrue(human.contains("- 補足：Button ## Fake Detail"))
        XCTAssertTrue(human.contains("  - \\# token：set ## Fake Direction → 24px ## Fake Target（large ## Fake Scale）"))
    }

    func testNewSupplementFieldsRenderHTMLAsTextWithoutClosingCoordinateDetails() throws {
        let markup = "<script>alert(1)</script></details> & <label> &lt;"
        var project = variantsProject()
        project.images[0].variant?.label = markup
        var link = correspondence(instruction: markup)
        link.id = markup
        link.target.imageRef = ImageRef(kind: .variant, value: markup)
        project.correspondences = [link]
        project.directives = [ProjectDirective(
            id: markup, type: .custom,
            referenceStyle: ReferenceStyle(named: nil, referenceImageId: markup, note: markup),
            tokenIntents: [TokenIntent(token: markup, direction: markup, target: markup, scale: markup)],
            appliesTo: DirectiveScope(scope: .componentClass, regionRect: nil, componentClass: markup),
            excludes: [markup], doNot: [markup], acceptanceCriteria: [markup], note: markup
        )]

        let human = try HumanSummaryRenderer().render(project: project, now: fixedDate)
        XCTAssertFalse(human.contains("<script>"), human)
        XCTAssertFalse(human.contains("<label>"), human)
        XCTAssertEqual(human.components(separatedBy: "</details>").count - 1, 1,
                       "renderer 自身の対応座標だけが details を閉じる")
        XCTAssertTrue(human.contains("&lt;script&gt;alert(1)&lt;/script&gt;&lt;/details&gt; &amp; &lt;label&gt; &amp;lt;"), human)
        XCTAssertFalse(human.contains("&amp;lt;script"), "版ラベルを二重にエスケープしない")
    }

    func testNoSupplementContentKeepsTheSupplementSectionAbsent() throws {
        var project = ProjectDocument.empty()
        project.annotations = [annotation(id: "A1", status: .candidate), annotation(id: "A2", status: .ignored)]
        let human = try HumanSummaryRenderer().render(project: project, now: fixedDate)
        XCTAssertFalse(human.contains("## 補足"), human)
    }

    func testExistingNotesAndConformanceKeepTheirExactSupplement() throws {
        var project = ProjectDocument.empty()
        project.annotations = [annotation(id: "A1")]
        project.verdicts = [
            ConformanceVerdict(annotationID: "A2", verdict: .satisfied, changedPixelRatio: 1, source: .auto),
            ConformanceVerdict(annotationID: "A3", verdict: .violated, changedPixelRatio: 0, source: .human),
            ConformanceVerdict(annotationID: "A4", verdict: .unclear, changedPixelRatio: 0, source: .auto)
        ]
        let human = try HumanSummaryRenderer().render(project: project, now: fixedDate)
        let supplement = try XCTUnwrap(human.range(of: "## 補足"))
        let expected = """
        ## 補足

        - 共有フロー

        ### 検証結果

        - 達成: 1 件 ／ 未達: 1 件 ／ 判定不能: 1 件
        """ + "\n"
        XCTAssertEqual(String(human[supplement.lowerBound...]), expected)
    }

    func testExportPackageIncludesSupplementaryContentThroughTheExistingEntryPoint() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        var project = ProjectDocument.empty()
        project.directives = [ProjectDirective(id: "D1", type: .modernize, note: "階層を維持する")]
        var link = correspondence()
        link.reference.imageRef = ImageRef(kind: .role, value: "source")
        link.target.imageRef = ImageRef(kind: .role, value: "source")
        project.correspondences = [link]
        var config = ExportConfig.default
        config.outputWidth = 600
        config.outputScale = 1
        config.includeHumanReadable = true
        config.includeSourceImages = false
        config.includeZoomedDetails = false

        let result = try await ExportRenderer().exportPackage(project: project, config: config, to: directory)
        let path = try XCTUnwrap(result.humanSummaryPath)
        let human = try String(contentsOf: path, encoding: .utf8)
        XCTAssertTrue(human.contains("#### D1 — モダン化"))
        XCTAssertTrue(human.contains("- 補足：階層を維持する"))
        XCTAssertTrue(human.contains("#### C7 — 不一致（MISMATCH）"))
        XCTAssertTrue(human.contains("- 補足：ボタンを揃える"))
        // 新しい人間向け本文によって、既存の機械可読成果物を書き換えない。
        XCTAssertEqual(try Data(contentsOf: result.annotationsJsonPath), try JSONRenderer().render(project: project))
        XCTAssertEqual(try String(contentsOf: result.markdownPath, encoding: .utf8),
                       try MarkdownRenderer().render(project: project))
    }
}
