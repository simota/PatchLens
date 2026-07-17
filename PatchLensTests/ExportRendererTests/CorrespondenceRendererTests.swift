import XCTest
import CoreGraphics
@testable import PatchLens

/// Correspondence（docs/spec/17）の Markdown / JSON 出力テスト。
/// SheetRenderer の描画確認は SheetRendererCorrespondenceTests.swift に分離する。
final class CorrespondenceRendererTests: XCTestCase {

    // MARK: - Fixtures

    /// variants モードの Web/App パリティプロジェクト（docs/examples/correspondence_annotations.json 相当）。
    private func makeVariantsProject() -> ProjectDocument {
        var project = ProjectDocument.empty()
        project.mode = .variants
        project.goal = "Bring App search bar to parity with Web."
        project.images = [
            ImageAsset(id: "web", role: .source, path: "assets/search-web.png",
                       width: 1440, height: 900, scale: 2.0, alignmentOffset: nil,
                       variant: VariantRef(key: "web", label: "Web")),
            ImageAsset(id: "app", role: .source, path: "assets/search-app.png",
                       width: 1170, height: 2532, scale: 3.0, alignmentOffset: nil,
                       variant: VariantRef(key: "app", label: "App"))
        ]
        project.correspondences = [
            Correspondence(
                id: "C1",
                reference: CorrespondenceEndpoint(
                    imageRef: ImageRef(kind: .variant, value: "web"),
                    rect: RectValue(x: 640, y: 120, width: 360, height: 48)
                ),
                target: CorrespondenceEndpoint(
                    imageRef: ImageRef(kind: .variant, value: "app"),
                    rect: RectValue(x: 32, y: 900, width: 1106, height: 64)
                ),
                parity: .missing,
                instruction: "Add the category filter chips to the App search bar to match Web.",
                priority: .high
            ),
            Correspondence(
                id: "C2",
                reference: CorrespondenceEndpoint(
                    imageRef: ImageRef(kind: .variant, value: "web"),
                    rect: RectValue(x: 1020, y: 120, width: 120, height: 48)
                ),
                target: CorrespondenceEndpoint(
                    imageRef: ImageRef(kind: .variant, value: "app"),
                    rect: RectValue(x: 980, y: 900, width: 158, height: 64)
                ),
                parity: .mismatch,
                instruction: "The App submit button uses a different label and color than Web; align them.",
                priority: .medium
            )
        ]
        return project
    }

    // MARK: - MarkdownRenderer: correspondences セクション出力

    func testMarkdownContainsCorrespondencesSection() throws {
        let project = makeVariantsProject()
        let md = try MarkdownRenderer().render(project: project)
        XCTAssertTrue(md.contains("## Correspondences"), "correspondences セクションヘッダが出力されること")
    }

    func testMarkdownC1ContainsMissingLabel() throws {
        let project = makeVariantsProject()
        let md = try MarkdownRenderer().render(project: project)
        // C1 は parity=missing → ラベルが "MISSING" で出力される。
        XCTAssertTrue(md.contains("MISSING"), "C1 の parity ラベル MISSING が出力されること")
    }

    func testMarkdownC2ContainsMismatchLabel() throws {
        let project = makeVariantsProject()
        let md = try MarkdownRenderer().render(project: project)
        XCTAssertTrue(md.contains("MISMATCH"), "C2 の parity ラベル MISMATCH が出力されること")
    }

    func testMarkdownC1ContainsImageRefLabel() throws {
        let project = makeVariantsProject()
        let md = try MarkdownRenderer().render(project: project)
        // エンドポイントは内部キー（variant=web）でなく、ユーザー設定の variant ラベルで表示する。
        // ヘッダ: "### C1   MISSING   App ← Web"（target ← reference）。
        XCTAssertTrue(md.contains("App ← Web"), "エンドポイントが variant ラベルで出力されること")
        XCTAssertFalse(md.contains("variant=web"), "内部 variant キーは出力しない")
        XCTAssertFalse(md.contains("variant=app"), "内部 variant キーは出力しない")
    }

    func testMarkdownC1ContainsCoords() throws {
        let project = makeVariantsProject()
        let md = try MarkdownRenderer().render(project: project)
        // C1 reference rect: x=640 y=120 w=360 h=48
        XCTAssertTrue(md.contains("x=640"), "reference x 座標が出力されること")
        XCTAssertTrue(md.contains("y=120"), "reference y 座標が出力されること")
    }

    func testMarkdownC1ContainsHumanInstruction() throws {
        let project = makeVariantsProject()
        let md = try MarkdownRenderer().render(project: project)
        // 基底文（baseSentence）は variant ラベル解決後 "Add to App the element present in Web — it is missing."
        // 構造化レイアウト B案では "What:" 行頭にアクション動詞 + 基底文が出る。
        XCTAssertTrue(md.contains("Add to App"), "baseSentence が variant ラベルで出力されること")
    }

    func testMarkdownC1ContainsPriority() throws {
        let project = makeVariantsProject()
        let md = try MarkdownRenderer().render(project: project)
        // 構造化レイアウト B案では "- **Priority:** High" 形式。"Priority:" の substring で十分。
        XCTAssertTrue(md.contains("Priority:") && md.contains("High"),
                      "C1 の priority が出力されること")
    }

    // MARK: - 構造化レイアウト（B案）契約（docs/spec/17）

    func testMarkdownC1ContainsWhatLabelAndActionVerb() throws {
        let project = makeVariantsProject()
        let md = try MarkdownRenderer().render(project: project)
        // "What:" ラベル + parity=missing → ADD アクション動詞が同じ行に出る。
        XCTAssertTrue(md.contains("What:"), "What ラベルが出力されること")
        XCTAssertTrue(md.contains("ADD"), "parity=missing のアクション動詞 ADD が出力されること")
    }

    func testMarkdownC1ContainsDetailLabel_WhenInstructionNonEmpty() throws {
        let project = makeVariantsProject()
        let md = try MarkdownRenderer().render(project: project)
        // 自由文 instruction があるとき "Detail:" 行が出る。
        XCTAssertTrue(md.contains("Detail:"), "Detail ラベルが出力されること")
        XCTAssertTrue(md.contains("Add the category filter chips to the App search bar to match Web."),
                      "Detail に自由文 instruction が含まれること")
    }

    func testMarkdownC1OmitsDetail_WhenInstructionEmpty() throws {
        var project = makeVariantsProject()
        // C1 の自由文を空にする（空白のみも detail=nil 扱い）。
        project.correspondences[0].instruction = "   "
        let md = try MarkdownRenderer().render(project: project)
        // 全体に Detail 行があるのは C2 のみ。C1 セクション内の Detail 出現を否定する。
        let c1Section = md.components(separatedBy: "### ").first(where: { $0.hasPrefix("C1") }) ?? ""
        XCTAssertFalse(c1Section.contains("Detail:"),
                       "instruction が空のとき C1 セクションには Detail 行が出ないこと")
    }

    func testMarkdownC1ContainsWhereLabelAndBothCoords() throws {
        let project = makeVariantsProject()
        let md = try MarkdownRenderer().render(project: project)
        XCTAssertTrue(md.contains("Where:"), "Where ラベルが出力されること")
        // reference / target 双方の座標が ";" で同じ行に併記される（プレフィックスは variant ラベル）。
        XCTAssertTrue(md.contains("Web @"), "reference 座標プレフィックスが variant ラベルで出力されること")
        XCTAssertTrue(md.contains("App @"), "target 座標プレフィックスが variant ラベルで出力されること")
    }

    func testMarkdownActionVerb_PerParityKind() throws {
        let project = makeVariantsProject()
        let md = try MarkdownRenderer().render(project: project)
        // C1=missing → ADD、C2=mismatch → ALIGN を同一文書内で両方検証する。
        XCTAssertTrue(md.contains("ADD"),   "missing のアクション動詞 ADD")
        XCTAssertTrue(md.contains("ALIGN"), "mismatch のアクション動詞 ALIGN")
    }

    // MARK: - actionVerb / baseSentence / detail（Correspondence モデル）

    func testActionVerb_AllParityKinds() {
        let endpoints = (
            ref: CorrespondenceEndpoint(
                imageRef: ImageRef(kind: .variant, value: "v1"),
                rect: RectValue(x: 0, y: 0, width: 10, height: 10)
            ),
            tgt: CorrespondenceEndpoint(
                imageRef: ImageRef(kind: .variant, value: "v2"),
                rect: RectValue(x: 0, y: 0, width: 10, height: 10)
            )
        )
        let cases: [(ParityKind, String)] = [
            (.missing, "ADD"), (.mismatch, "ALIGN"),
            (.extra, "REMOVE"), (.shouldMatch, "MATCH")
        ]
        for (parity, expected) in cases {
            let c = Correspondence(id: "C1", reference: endpoints.ref, target: endpoints.tgt,
                                   parity: parity, instruction: "x", priority: .medium)
            XCTAssertEqual(c.actionVerb, expected, "parity=\(parity) → actionVerb=\(expected)")
        }
    }

    func testDetail_IsNilForEmptyOrWhitespace() {
        let ref = CorrespondenceEndpoint(
            imageRef: ImageRef(kind: .variant, value: "v1"),
            rect: RectValue(x: 0, y: 0, width: 10, height: 10)
        )
        let tgt = CorrespondenceEndpoint(
            imageRef: ImageRef(kind: .variant, value: "v2"),
            rect: RectValue(x: 0, y: 0, width: 10, height: 10)
        )
        for empty in ["", "   ", "\n\t "] {
            let c = Correspondence(id: "C1", reference: ref, target: tgt,
                                   parity: .mismatch, instruction: empty, priority: .medium)
            XCTAssertNil(c.detail, "空または空白のみの instruction では detail=nil")
        }
    }

    func testBaseSentence_DoesNotIncludeFreeText() {
        let ref = CorrespondenceEndpoint(
            imageRef: ImageRef(kind: .variant, value: "v1"),
            rect: RectValue(x: 0, y: 0, width: 10, height: 10)
        )
        let tgt = CorrespondenceEndpoint(
            imageRef: ImageRef(kind: .variant, value: "v2"),
            rect: RectValue(x: 0, y: 0, width: 10, height: 10)
        )
        let c = Correspondence(id: "C1", reference: ref, target: tgt,
                               parity: .mismatch, instruction: "ログアウト機能を追加", priority: .medium)
        // baseSentence は parity 固定文のみで、自由文は含めない（detail に分離）。
        XCTAssertFalse(c.baseSentence.contains("ログアウト"),
                       "baseSentence は自由文を含まない（detail に分離）")
        XCTAssertEqual(c.detail, "ログアウト機能を追加")
    }

    /// 回帰: ユーザーが設定した variant ラベル（内部キー v1/v2 とは異なる）が
    /// Correspondence のエンドポイント表示・基底文・座標プレフィックスに反映されること。
    /// 旧実装は内部キー（variant=v1）を生表示しておりラベルが反映されなかった。
    func testCustomVariantLabelsAppearInCorrespondence() throws {
        var project = ProjectDocument.empty(mode: .variants)
        project.images = [
            ImageAsset(id: "v1", role: .source, path: "a.png", width: 100, height: 100, scale: 1,
                       alignmentOffset: nil, variant: VariantRef(key: "v1", label: "iPhone 15")),
            ImageAsset(id: "v2", role: .source, path: "b.png", width: 100, height: 100, scale: 1,
                       alignmentOffset: nil, variant: VariantRef(key: "v2", label: "Pixel 9"))
        ]
        project.correspondences = [
            Correspondence(
                id: "C1",
                reference: CorrespondenceEndpoint(imageRef: ImageRef(kind: .variant, value: "v1"),
                                                  rect: RectValue(x: 30, y: 1020, width: 737, height: 474)),
                target: CorrespondenceEndpoint(imageRef: ImageRef(kind: .variant, value: "v2"),
                                               rect: RectValue(x: 34, y: 1220, width: 1146, height: 468)),
                parity: .mismatch, instruction: "引用リポストが正しく表示されない", priority: .medium
            )
        ]
        let md = try MarkdownRenderer().render(project: project)
        XCTAssertTrue(md.contains("Pixel 9 ← iPhone 15"), "ヘッダがユーザー設定ラベルで表示される; got:\n\(md)")
        XCTAssertTrue(md.contains("Make Pixel 9 match iPhone 15"), "基底文がラベルで表示される")
        XCTAssertTrue(md.contains("iPhone 15 @"), "座標プレフィックスがラベルで表示される")
        XCTAssertFalse(md.contains("variant=v1"), "内部キーは表示しない")
        XCTAssertFalse(md.contains("variant=v2"), "内部キーは表示しない")
    }

    func testMarkdownNoCorrespondencesSection_WhenEmpty() throws {
        var project = makeVariantsProject()
        project.correspondences = []
        let md = try MarkdownRenderer().render(project: project)
        XCTAssertFalse(md.contains("## Correspondences"), "correspondences が空のときセクションを出力しないこと")
    }

    // MARK: - JSONRenderer: correspondences 配列出力

    private func decode(_ data: Data) throws -> [String: Any] {
        try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    func testJSONContainsCorrespondencesArray() throws {
        let project = makeVariantsProject()
        let data = try JSONRenderer().render(project: project)
        let json = try decode(data)
        let corrs = try XCTUnwrap(json["correspondences"] as? [[String: Any]],
                                   "correspondences 配列がトップレベルに存在すること")
        XCTAssertEqual(corrs.count, 2)
    }

    func testJSONCorrespondenceC1Fields() throws {
        let project = makeVariantsProject()
        let data = try JSONRenderer().render(project: project)
        let json = try decode(data)
        let corrs = try XCTUnwrap(json["correspondences"] as? [[String: Any]])
        // id 昇順ソートで C1 が先頭になる（sortedKeys 指定のため）。
        let c1 = try XCTUnwrap(corrs.first(where: { ($0["id"] as? String) == "C1" }))
        XCTAssertEqual(c1["parity"] as? String, "missing")
        XCTAssertEqual(c1["priority"] as? String, "high")
        XCTAssertFalse((c1["instruction"] as? String ?? "").isEmpty, "instruction が空でないこと")
    }

    func testJSONCorrespondenceC1Reference() throws {
        let project = makeVariantsProject()
        let data = try JSONRenderer().render(project: project)
        let json = try decode(data)
        let corrs = try XCTUnwrap(json["correspondences"] as? [[String: Any]])
        let c1 = try XCTUnwrap(corrs.first(where: { ($0["id"] as? String) == "C1" }))
        let reference = try XCTUnwrap(c1["reference"] as? [String: Any])
        let imageRef  = try XCTUnwrap(reference["imageRef"] as? [String: Any])
        XCTAssertEqual(imageRef["kind"] as? String, "variant")
        XCTAssertEqual(imageRef["value"] as? String, "web")
        let rect = try XCTUnwrap(reference["rect"] as? [String: Any])
        XCTAssertEqual(rect["x"] as? CGFloat, 640)
    }

    func testJSONEmptyCorrespondences_WhenNone() throws {
        var project = makeVariantsProject()
        project.correspondences = []
        let data = try JSONRenderer().render(project: project)
        let json = try decode(data)
        let corrs = try XCTUnwrap(json["correspondences"] as? [[String: Any]])
        XCTAssertEqual(corrs.count, 0, "correspondences が空のとき空配列を出力すること")
    }
}
