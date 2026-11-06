import XCTest
import CoreGraphics
@testable import PatchLens

/// 注釈の表示ラベル（docs/spec/07）。内部 ID（`annotation.id` = annotationSeq 由来の安定キー）とは別に、
/// ユーザー表示とエクスポートには `annotations` 配列順から導出する 1 始まりの連番 `A1..An` を使う。
/// 削除で繰り上がり欠番が出ない・常に A1 始まり、というユーザー体験を保証する回帰テスト。
final class AnnotationDisplayLabelTests: XCTestCase {

    // MARK: - Helpers

    private func annotation(
        id: String,
        priority: AnnotationPriority = .medium,
        doNotChange: Bool = false,
        targetRect: RectValue? = RectValue(x: 0, y: 0, width: 10, height: 10),
        status: AnnotationStatus = .confirmed
    ) -> Annotation {
        Annotation(
            id: id, type: doNotChange ? .constraint : .spacing, mode: .single,
            targetRect: targetRect, beforeRect: nil, afterRect: nil, callout: nil,
            instruction: "Instruction for \(id).",
            before: nil, after: nil, priority: priority,
            classification: nil, doNotChange: doNotChange, tags: [], status: status
        )
    }

    @MainActor
    private func makeRectVM() -> ProjectViewModel {
        let vm = ProjectViewModel()
        vm.newProject(mode: .single)
        vm.project.images = [
            ImageAsset(id: "src", role: .source, path: "/dev/null/src.png",
                       width: 100, height: 100, scale: 1, alignmentOffset: nil)
        ]
        return vm
    }

    private func rect(_ x: CGFloat) -> CGRect { CGRect(x: x, y: 10, width: 20, height: 20) }

    // MARK: - Model: 配列順で 1 始まりに採番（内部 ID が飛んでいても連番ラベル）

    func testDisplayLabelsAreContiguousByArrayOrder() {
        var doc = ProjectDocument.empty()
        // 内部 ID は欠番・順不同（削除履歴のあるプロジェクトを模す）。
        doc.annotations = [annotation(id: "A2"), annotation(id: "A5"), annotation(id: "A3")]
        let labels = doc.annotationDisplayLabels
        XCTAssertEqual(labels["A2"], "A1", "配列先頭は常に A1")
        XCTAssertEqual(labels["A5"], "A2")
        XCTAssertEqual(labels["A3"], "A3")
        XCTAssertEqual(doc.annotationDisplayLabel(for: "A5"), "A2")
        // 未登録 ID（削除済み参照）は表示ラベルと衝突しない形にする。内部 ID（A<seq>）は表示
        // ラベル（A<index+1>）と同じ書式のため、素通しすると生存注釈の表示ラベルと衝突する。
        XCTAssertEqual(doc.annotationDisplayLabel(for: "A9"), "A9 (removed)",
                       "削除済み参照は \"(removed)\" 付きで生存注釈の表示ラベルと区別する")
    }

    /// 単発参照は辞書を作らずに引くが、結果は `annotationDisplayLabels` の値と常に一致する。
    /// 編集途中の値に重複 ID があっても辞書と同じく後の注釈の番号を返し、正準等価な ID も同一視する。
    func testSingleLookupMatchesLabelMapIncludingDuplicateIDs() {
        var doc = ProjectDocument.empty()
        doc.annotations = [
            annotation(id: "A1"), annotation(id: "A4"), annotation(id: "A1"),
            annotation(id: "caf\u{E9}"), annotation(id: "cafe\u{301}")
        ]
        let labels = doc.annotationDisplayLabels
        for id in ["A1", "A4", "caf\u{E9}", "cafe\u{301}", "A7", ""] {
            XCTAssertEqual(doc.annotationDisplayLabel(for: id), labels[id] ?? "\(id) (removed)", id)
        }
        XCTAssertEqual(doc.annotationDisplayLabel(for: "A1"), "A3", "重複 ID は辞書と同じく後勝ち")
        XCTAssertEqual(doc.annotationDisplayLabel(for: "caf\u{E9}"), "A5")
        XCTAssertEqual(ProjectDocument.empty().annotationDisplayLabel(for: "A1"), "A1 (removed)")
    }

    // MARK: - 削除で表示ラベルが繰り上がる（欠番が出ない）。内部 ID は不変。

    @MainActor
    func testDeleteRenumbersDisplayLabelsButKeepsInternalIDs() throws {
        let vm = makeRectVM()
        let mapper = CoordinateMapper(viewOrigin: .zero, zoom: 1.0, imageScale: 1.0)
        let a1 = try XCTUnwrap(vm.addRectangleAnnotation(viewRect: rect(0), mapper: mapper))
        let a2 = try XCTUnwrap(vm.addRectangleAnnotation(viewRect: rect(30), mapper: mapper))
        let a3 = try XCTUnwrap(vm.addRectangleAnnotation(viewRect: rect(60), mapper: mapper))
        XCTAssertEqual([a1.id, a2.id, a3.id], ["A1", "A2", "A3"])

        // 先頭（内部 A1）を削除 → 内部 ID は A2, A3 のまま、表示ラベルは A1, A2 へ繰り上がる。
        vm.deleteAnnotation(id: a1.id)
        let labels = vm.project.annotationDisplayLabels
        XCTAssertEqual(vm.project.annotations.map(\.id), ["A2", "A3"], "内部 ID は再利用せず不変")
        XCTAssertEqual(labels["A2"], "A1", "削除後は表示ラベルが A1 から繰り上がる（欠番なし）")
        XCTAssertEqual(labels["A3"], "A2")
    }

    // MARK: - ユーザー報告の核心: 作成 → undo → 再作成 で表示ラベルが A1 に戻る

    @MainActor
    func testUndoThenCreateShowsLabelA1() throws {
        let vm = makeRectVM()
        let mapper = CoordinateMapper(viewOrigin: .zero, zoom: 1.0, imageScale: 1.0)
        let first = try XCTUnwrap(vm.addRectangleAnnotation(viewRect: rect(0), mapper: mapper))
        XCTAssertEqual(first.id, "A1")
        vm.commitUndoCheckpoint()
        vm.undo()
        XCTAssertTrue(vm.project.annotations.isEmpty, "undo で注釈が消える")

        // 再作成: 内部 ID は再利用しないため A2 だが、表示ラベルは A1 から始まる。
        let again = try XCTUnwrap(vm.addRectangleAnnotation(viewRect: rect(0), mapper: mapper))
        XCTAssertEqual(again.id, "A2", "内部 ID は単調増加で再利用しない")
        XCTAssertEqual(vm.project.annotationDisplayLabel(for: again.id), "A1",
                       "undo 後の再作成でも表示番号は A1 から始まる（A2 始まりにならない）")
    }

    // MARK: - エクスポート（Markdown / JSON）が表示ラベルを焼き込む

    func testMarkdownAndJSONUseDisplayLabels() throws {
        var project = ProjectDocument.empty()
        project.goal = "Renumber check"
        // 内部 ID に欠番（A2, A5）。表示は A1, A2 になるべき。
        project.annotations = [
            annotation(id: "A2", priority: .high),
            annotation(id: "A5", priority: .high)
        ]
        project.relations = [
            Relation(id: "R1", from: "A5", to: "A2", kind: .align, axis: .top)
        ]

        let md = try MarkdownRenderer().render(project: project, imageSize: CGSize(width: 100, height: 100))
        XCTAssertTrue(md.contains("### A1 - Spacing"), "先頭注釈は表示ラベル A1")
        XCTAssertTrue(md.contains("### A2 - Spacing"), "2 番目は表示ラベル A2")
        XCTAssertFalse(md.contains("### A5"), "内部 ID A5 は出力しない")
        // Relation の human instruction も表示ラベルへ写像（A5→A2 ではなく A2→A1）。
        XCTAssertTrue(md.contains("Align A1 to A2 on the top edge"),
                      "relation も内部 ID ではなく表示ラベルで出力する")

        let data = try JSONRenderer().render(project: project, imageSize: CGSize(width: 100, height: 100))
        let json = try JSONSerialization.jsonObject(with: data) as! [String: Any]
        let annotations = json["annotations"] as! [[String: Any]]
        XCTAssertEqual(annotations.map { $0["id"] as! String }, ["A1", "A2"],
                       "JSON の注釈 id も表示ラベル")
        let relations = json["relations"] as! [[String: Any]]
        let r = relations[0]
        XCTAssertEqual(r["from"] as! String, "A2", "relation.from も表示ラベルへ写像")
        XCTAssertEqual(r["to"] as! String, "A1", "relation.to も表示ラベルへ写像")
    }
}
