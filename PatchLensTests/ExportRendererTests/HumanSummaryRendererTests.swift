import XCTest
import CoreGraphics
@testable import PatchLens

/// 人間向け `human_summary.md` レンダラの最小カバレッジ（docs/spec/18）。
/// 詳細な golden / 文体マッピングは専用テストでカバーする。
final class HumanSummaryRendererTests: XCTestCase {

    // MARK: - Helpers

    private func makeAnnotation(
        id: String,
        type: AnnotationType = .spacing,
        instruction: String = "デフォルト指示",
        priority: AnnotationPriority = .medium,
        doNotChange: Bool = false,
        status: AnnotationStatus = .confirmed,
        constraintReason: ConstraintReason? = nil,
        targetRect: RectValue? = nil
    ) -> Annotation {
        Annotation(
            id: id,
            type: type,
            mode: .single,
            targetRect: targetRect,
            beforeRect: nil,
            afterRect: nil,
            callout: nil,
            instruction: instruction,
            before: nil,
            after: nil,
            priority: priority,
            classification: nil,
            doNotChange: doNotChange,
            tags: [],
            status: status,
            constraintReason: constraintReason
        )
    }

    private let fixedDate = Date(timeIntervalSince1970: 1_750_000_000) // 2025-06-15 JST 付近

    // MARK: - Empty project

    func testEmptyProjectRendersStructureWithoutChanges() throws {
        var project = ProjectDocument.empty()
        project.title = "ログインフォーム"
        project.goal = "全幅化する"

        let md = try HumanSummaryRenderer().render(project: project, now: fixedDate)

        XCTAssertTrue(md.contains("# ログインフォーム"), "タイトルは日本語のまま埋め込まれる")
        XCTAssertTrue(md.contains("## 概要"))
        XCTAssertTrue(md.contains("全幅化する"))
        XCTAssertTrue(md.contains("## サマリー"))
        XCTAssertTrue(md.contains("- 変更: 0 件"))
        XCTAssertTrue(md.contains("- 変更しない範囲: 0 件"))
        XCTAssertTrue(md.contains("## 変更詳細"))
        XCTAssertTrue(md.contains("変更項目はありません。"), "confirmed 0 件は空表記を出す")
    }

    // MARK: - Confirmed change

    func testConfirmedChangeRendersHeadlineAndCoordinates() throws {
        var project = ProjectDocument.empty()
        project.title = "Login Fix"
        project.goal = "ログインフォームを整える"
        project.annotations = [
            makeAnnotation(
                id: "A1",
                type: .copy,
                instruction: "ログインボタンの文言を変える",
                priority: .high,
                targetRect: RectValue(x: 660, y: 520, width: 360, height: 48)
            )
        ]

        let md = try HumanSummaryRenderer().render(project: project, now: fixedDate)

        XCTAssertTrue(md.contains("### 変更 1 — 文言変更 (A1)"))
        XCTAssertTrue(md.contains("- ログインボタンの文言を変える"))
        XCTAssertTrue(md.contains("- 優先度：高"))
        XCTAssertTrue(md.contains("<details><summary>座標</summary>"))
        XCTAssertTrue(md.contains("- 対象：x=660, y=520, 幅 360, 高さ 48 (Image Coordinate)"))
    }

    // MARK: - Do not change (constraint)

    func testConstraintAppearsInDoNotChangeSection() throws {
        var project = ProjectDocument.empty()
        project.title = "保護領域あり"
        project.annotations = [
            makeAnnotation(
                id: "A1",
                type: .spacing,
                instruction: "余白を 16 → 24",
                priority: .high,
                targetRect: RectValue(x: 10, y: 10, width: 200, height: 40)
            ),
            makeAnnotation(
                id: "A2",
                type: .constraint,
                instruction: "ヘッダーロゴ領域は変更しない",
                priority: .high,
                doNotChange: true,
                constraintReason: .brandLock
            )
        ]

        let md = try HumanSummaryRenderer().render(project: project, now: fixedDate)

        XCTAssertTrue(md.contains("## 変更しない範囲"), "constraint がある時のみセクションが出る")
        XCTAssertTrue(md.contains("（A2）"), "ID が括弧書きで併記される")
        XCTAssertTrue(md.contains("ブランド要件"), "constraintReason は日本語化される")
        XCTAssertFalse(md.contains("### 変更 2"), "constraint は変更詳細に出ない")
    }

    /// 保護領域の見出しは指示文の 1 行目。1 行の指示文は本文に繰り返さず、2 行目以降だけを足す。
    func testConstraintLineDoesNotRepeatItsLabel() throws {
        var project = ProjectDocument.empty()
        project.annotations = [
            makeAnnotation(id: "A1", type: .constraint, instruction: "Keep the logo",
                           doNotChange: true, constraintReason: .brandLock),
            makeAnnotation(id: "A2", type: .constraint, instruction: "Keep the nav bar\nIncluding its icons",
                           doNotChange: true, constraintReason: .layoutLock)
        ]

        let lines = try HumanSummaryRenderer().render(project: project, now: fixedDate)
            .components(separatedBy: "\n")

        XCTAssertTrue(lines.contains("- **Keep the logo**（A1）：ブランド要件"), lines.joined(separator: "\n"))
        XCTAssertTrue(lines.contains("- **Keep the nav bar**（A2）：レイアウト固定 — Including its icons"),
                      lines.joined(separator: "\n"))
    }

    // MARK: - Notes

    /// note は「補足」章にだけ 1 回書き、「変更詳細」へ変更として重複させない（spec/18 §章構成）。
    func testNoteIsListedOnceUnderSupplement() throws {
        var project = ProjectDocument.empty()
        project.annotations = [
            makeAnnotation(id: "A1", type: .copy, instruction: "文言を変える"),
            makeAnnotation(id: "A2", type: .note, instruction: "サインアップと共有の画面")
        ]

        let md = try HumanSummaryRenderer().render(project: project, now: fixedDate)

        XCTAssertEqual(md.components(separatedBy: "サインアップと共有の画面").count - 1, 1, md)
        XCTAssertFalse(md.contains("— メモ (A2)"), "note は変更詳細の見出しを持たない")
        let supplement = try XCTUnwrap(md.range(of: "## 補足"))
        XCTAssertNotNil(md.range(of: "- サインアップと共有の画面", range: supplement.upperBound..<md.endIndex), md)
        XCTAssertTrue(md.contains("### 変更 1 — 文言変更 (A1)"))
        // サマリーの件数も変更詳細と一致させ、note は別行で数える。
        XCTAssertTrue(md.contains("- 変更: 1 件（文言変更 1）"), md)
        XCTAssertTrue(md.contains("- 優先度: 中 1"), md)
        XCTAssertTrue(md.contains("- メモ: 1 件（「補足」に記載）"), md)
    }

    /// variants の note に版別指示があれば、「補足」でも版ラベル付きで残す。
    func testVariantNoteOverridesAreKeptUnderSupplement() throws {
        var project = ProjectDocument.empty(mode: .variants)
        project.images = [
            ImageAsset(id: "web", role: .source, path: "/dev/null/web.png", width: 1440, height: 900, scale: 2,
                       alignmentOffset: nil, variant: VariantRef(key: "web", label: "Web"))
        ]
        var note = makeAnnotation(id: "A1", type: .note, instruction: "共有フロー")
        note.mode = .variants
        note.variantRects = [VariantRect(variantKey: "web", rect: RectValue(x: 10, y: 10, width: 100, height: 30))]
        note.variantInstructions = [VariantInstruction(variantKey: "web", instruction: "Web はサインアップと共有")]
        project.annotations = [note]

        let lines = try HumanSummaryRenderer().render(project: project, now: fixedDate)
            .components(separatedBy: "\n")
        let supplement = try XCTUnwrap(lines.firstIndex(of: "## 補足"), lines.joined(separator: "\n"))
        XCTAssertEqual(lines[supplement + 2], "- 共有フロー")
        XCTAssertEqual(lines[supplement + 3], "  - Web：Web はサインアップと共有")
    }

    // MARK: - Move

    /// destinationRect と destinationAnchor を併用した move は、Δ とアンカーの両方を書く
    ///（instructions.md / annotations.json と同じく、アンカーを落とさない）。
    func testMoveWithRectAndAnchorKeepsBoth() throws {
        var move = makeAnnotation(id: "A1", type: .move, instruction: "ログインボタンを移動",
                                  targetRect: RectValue(x: 100, y: 400, width: 120, height: 40))
        move.destinationRect = RectValue(x: 420, y: 220, width: 120, height: 40)
        move.moveDelta = MoveDelta(dx: 320, dy: -180)
        move.destinationAnchor = DestinationAnchor(relativeTo: "header", placement: .insideEnd)
        var project = ProjectDocument.empty()
        project.annotations = [move]

        let md = try HumanSummaryRenderer().render(project: project, now: fixedDate)

        XCTAssertTrue(md.contains("- 移動の変位：Δ (+320, -180) ／ 移動先：header（inside-end）"), md)
    }

    /// アンカーだけの move は従来どおりアンカー文だけを書く。
    func testMoveWithAnchorOnly() throws {
        var move = makeAnnotation(id: "A1", type: .move, instruction: "移動")
        move.destinationAnchor = DestinationAnchor(relativeTo: "footer", placement: .above)
        var project = ProjectDocument.empty()
        project.annotations = [move]

        let md = try HumanSummaryRenderer().render(project: project, now: fixedDate)

        XCTAssertTrue(md.contains("- 移動先：footer（above）"), md)
        XCTAssertFalse(md.contains("移動の変位"), md)
    }

    // MARK: - Type breakdown is sorted and localized

    func testTypeBreakdownIsLocalized() throws {
        var project = ProjectDocument.empty()
        project.title = "複合"
        project.annotations = [
            makeAnnotation(id: "A1", type: .move, instruction: "移動", priority: .high),
            makeAnnotation(id: "A2", type: .copy, instruction: "文言変更", priority: .medium),
            makeAnnotation(id: "A3", type: .spacing, instruction: "余白", priority: .low)
        ]

        let md = try HumanSummaryRenderer().render(project: project, now: fixedDate)

        XCTAssertTrue(md.contains("- 変更: 3 件"), "件数は合計を反映する")
        XCTAssertTrue(md.contains("文言変更"), "type の日本語ラベルがサマリーに現れる")
        XCTAssertTrue(md.contains("移動"))
        XCTAssertTrue(md.contains("余白調整"))
        XCTAssertTrue(md.contains("- 優先度: 高 1 / 中 1 / 低 1"))
    }

    // MARK: - Single instruction field (docs/spec/18)

    /// 単一 instruction を日本語で書けば人間向け本文・概要にそのまま使われる。
    func testJapaneseInstructionUsedDirectly() throws {
        var project = ProjectDocument.empty()
        project.title = "JA body"
        project.goal = "日本語の目的"
        project.annotations = [
            makeAnnotation(id: "A1", type: .copy, instruction: "日本語の指示本文", priority: .high)
        ]

        let md = try HumanSummaryRenderer().render(project: project, now: fixedDate)

        XCTAssertTrue(md.contains("- 日本語の指示本文"), "instruction が本文にそのまま使われる")
        XCTAssertTrue(md.contains("日本語の目的"), "goal が概要にそのまま使われる")
    }

    /// instruction が英語でも人間向け出力はそのまま表示する（言語はユーザー入力のまま）。
    func testEnglishInstructionUsedDirectly() throws {
        var project = ProjectDocument.empty()
        project.title = "EN body"
        project.goal = "English goal only"
        project.annotations = [
            makeAnnotation(id: "A1", type: .copy, instruction: "English instruction only.", priority: .high)
        ]

        let md = try HumanSummaryRenderer().render(project: project, now: fixedDate)

        XCTAssertTrue(md.contains("- English instruction only."), "instruction はそのまま表示される")
        XCTAssertTrue(md.contains("English goal only"), "goal はそのまま表示される")
    }

    /// 人間向けサマリーの概要も同じ規則で、目的の改行を保ちつつ見出しを作らせない。
    func testMultilineGoalKeepsLinesButCannotInjectHeadings() throws {
        var project = ProjectDocument.empty()
        project.goal = "ログイン画面を整える。\n## 変更しない\n```"
        project.annotations = [makeAnnotation(id: "A1")]

        let md = try HumanSummaryRenderer().render(project: project, now: fixedDate)
        let lines = md.components(separatedBy: "\n")

        XCTAssertTrue(lines.contains("ログイン画面を整える。"))
        XCTAssertTrue(lines.contains("\\## 変更しない"))
        XCTAssertTrue(lines.contains("\\```"))
        XCTAssertFalse(lines.contains("## 変更しない"))
    }

    /// タイトル・画面名・作成者は見出しやメタ行へ埋め込む 1 行フィールド。改行で節や箇条書きを足させない。
    func testSingleLineMetadataCannotInjectStructure() throws {
        var project = ProjectDocument.empty()
        project.title = "ログイン\n## 変更しない範囲\n- 何も変えない"
        project.screenName = "Login\r# 画面"
        project.preparedBy = "Reviewer\u{2028}- 承認済み"
        project.annotations = [makeAnnotation(id: "A1")]

        let md = try HumanSummaryRenderer().render(project: project, now: fixedDate)
        let lines = md.components(separatedBy: "\n")

        XCTAssertTrue(lines.contains("# ログイン ## 変更しない範囲 - 何も変えない"))
        XCTAssertFalse(lines.contains("## 変更しない範囲"), "制約 0 件なので節見出し自体が出ない: \(md)")
        XCTAssertFalse(lines.contains("- 何も変えない"))
        XCTAssertFalse(lines.contains("# 画面"))
        XCTAssertFalse(lines.contains("- 承認済み"))
        XCTAssertTrue(lines.contains { $0.hasPrefix("更新日時: ") && $0.hasSuffix("画面: Login # 画面") })
        XCTAssertTrue(lines.contains("作成者: Reviewer - 承認済み"))
    }

    // MARK: - Variants

    /// 版別に上書きした指示文は、instructions.md と同じく版ラベル付きで出す（docs/spec/16 出力時の優先順位）。
    func testVariantInstructionOverridesAreListedByLabel() throws {
        var project = ProjectDocument.empty(mode: .variants)
        project.images = [
            ImageAsset(id: "web", role: .source, path: "/dev/null/web.png", width: 1440, height: 900, scale: 2,
                       alignmentOffset: nil, variant: VariantRef(key: "web", label: "Web"))
        ]
        var change = makeAnnotation(id: "A1", type: .layout, instruction: "Make the CTA full-width.")
        change.mode = .variants
        change.variantRects = [VariantRect(variantKey: "web", rect: RectValue(x: 10, y: 10, width: 100, height: 30))]
        change.variantInstructions = [VariantInstruction(variantKey: "web", instruction: "Stay within the 720px form column.")]
        project.annotations = [change]

        let md = try HumanSummaryRenderer().render(project: project, now: fixedDate)

        XCTAssertTrue(md.contains("- Web：Stay within the 720px form column."), md)
    }

    /// constraint の版別指示も instructions.md と同じく「変更しない範囲」に版ラベル付きで出す。
    func testVariantConstraintOverridesAreListedUnderConstraints() throws {
        var project = ProjectDocument.empty(mode: .variants)
        project.images = [
            ImageAsset(id: "web", role: .source, path: "/dev/null/web.png", width: 1440, height: 900, scale: 2,
                       alignmentOffset: nil, variant: VariantRef(key: "web", label: "Web"))
        ]
        var constraint = makeAnnotation(id: "A1", type: .constraint, instruction: "Do not change this area.",
                                        doNotChange: true)
        constraint.mode = .variants
        constraint.variantRects = [VariantRect(variantKey: "web", rect: RectValue(x: 10, y: 10, width: 100, height: 30))]
        constraint.variantInstructions = [VariantInstruction(variantKey: "web", instruction: "Keep the logo at 48px.")]
        project.annotations = [constraint]

        let lines = try HumanSummaryRenderer().render(project: project, now: fixedDate)
            .components(separatedBy: "\n")
        guard let heading = lines.firstIndex(of: "## 変更しない範囲") else {
            return XCTFail("missing constraints section:\n\(lines.joined(separator: "\n"))")
        }
        XCTAssertTrue(lines[heading...].contains("  - Web：Keep the logo at 48px."), lines.joined(separator: "\n"))
    }

    /// 版別指示は instructions.md / annotations.json と同じく mode=variants のときだけ出す。
    /// variant 付き画像が残る他モードの project でも、他の出力に無い指示を足さない。
    func testVariantInstructionOverridesAreOmittedOutsideVariantsMode() throws {
        var project = ProjectDocument.empty(mode: .beforeAfter)
        project.images = [
            ImageAsset(id: "web", role: .source, path: "/dev/null/web.png", width: 1440, height: 900, scale: 2,
                       alignmentOffset: nil, variant: VariantRef(key: "web", label: "Web"))
        ]
        var change = makeAnnotation(id: "A1", type: .layout, instruction: "Make the CTA full-width.")
        change.variantRects = [VariantRect(variantKey: "web", rect: RectValue(x: 10, y: 10, width: 100, height: 30))]
        change.variantInstructions = [VariantInstruction(variantKey: "web", instruction: "Stay within the 720px form column.")]
        project.annotations = [change]

        let md = try HumanSummaryRenderer().render(project: project, now: fixedDate)

        XCTAssertFalse(md.contains("Stay within the 720px form column."), md)
    }

    /// 変更禁止のメモは「変更しない範囲」にだけ書く。「補足」へ重ねて出すと、サマリーの件数と合わない。
    func testDoNotChangeNoteIsListedOnlyUnderConstraints() throws {
        var project = ProjectDocument.empty()
        project.annotations = [
            makeAnnotation(id: "A1", type: .note, instruction: "LOCKED-NOTE-BODY", doNotChange: true),
            makeAnnotation(id: "A2", type: .note, instruction: "PLAIN-NOTE-BODY")
        ]

        let human = try HumanSummaryRenderer().render(project: project)
        XCTAssertEqual(human.components(separatedBy: "LOCKED-NOTE-BODY").count - 1, 1, human)
        XCTAssertEqual(human.components(separatedBy: "PLAIN-NOTE-BODY").count - 1, 1, human)
        XCTAssertTrue(human.contains("- 変更しない範囲: 1 件"), human)
    }
}
