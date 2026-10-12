import XCTest
import CoreGraphics
@testable import PatchLens

/// F6 — 注釈 ID 安定性の回帰テスト（docs/spec/07）。
/// 注釈 ID は単調増加カウンタ `ProjectDocument.annotationSeq` で採番し、削除済み番号を再利用しない。
/// これにより外部ドキュメント（Issue / PR）が `A3` を参照しても別注釈へ振り直されない。
final class StableAnnotationIDTests: XCTestCase {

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

    // MARK: - 削除後に番号を再利用しない（核心）

    @MainActor
    func testDeletedNumberIsNotReused() throws {
        let vm = makeRectVM()
        let mapper = CoordinateMapper(viewOrigin: .zero, zoom: 1.0, imageScale: 1.0)
        let a1 = try XCTUnwrap(vm.addRectangleAnnotation(viewRect: rect(0), mapper: mapper))
        let a2 = try XCTUnwrap(vm.addRectangleAnnotation(viewRect: rect(30), mapper: mapper))
        let a3 = try XCTUnwrap(vm.addRectangleAnnotation(viewRect: rect(60), mapper: mapper))
        XCTAssertEqual([a1.id, a2.id, a3.id], ["A1", "A2", "A3"])

        // 最大番号 A3 を削除してから新規作成しても A3 は再利用されず A4 になる。
        vm.deleteAnnotation(id: a3.id)
        let a4 = try XCTUnwrap(vm.addRectangleAnnotation(viewRect: rect(60), mapper: mapper))
        XCTAssertEqual(a4.id, "A4", "削除済み番号 A3 を再利用してはならない")

        // 途中（A1）を削除しても採番は単調増加を維持する。
        vm.deleteAnnotation(id: a1.id)
        let a5 = try XCTUnwrap(vm.addRectangleAnnotation(viewRect: rect(0), mapper: mapper))
        XCTAssertEqual(a5.id, "A5")
    }

    // MARK: - decode 自己修復: annotationSeq < 既存最大 を load 時に補正

    func testDecodeRepairsCounterFromExistingAnnotations() throws {
        var doc = ProjectDocument.empty(mode: .single)
        doc.annotations = [makeAnnotation("A1"), makeAnnotation("A2"), makeAnnotation("A3")]
        doc.annotationSeq = 0 // 旧プロジェクト相当（カウンタ未永続 / 不整合）

        let data = try JSONEncoder().encode(doc)
        let decoded = try JSONDecoder().decode(ProjectDocument.self, from: data)

        XCTAssertEqual(decoded.annotationSeq, 3, "decode 時に既存注釈の最大番号へ自己修復する")
    }

    // MARK: - round-trip: 永続値が既存最大より大きければそれを保持（削除済み高水位の保存）

    func testDecodePreservesHigherPersistedCounter() throws {
        var doc = ProjectDocument.empty(mode: .single)
        // A3 まで作って A3 を削除した後の状態: 残りは A1,A2 だが高水位は 3。
        doc.annotations = [makeAnnotation("A1"), makeAnnotation("A2")]
        doc.annotationSeq = 3

        let data = try JSONEncoder().encode(doc)
        let decoded = try JSONDecoder().decode(ProjectDocument.self, from: data)

        XCTAssertEqual(decoded.annotationSeq, 3, "永続化された高水位 (>既存最大) は保持される")
    }

    // MARK: - load 後の再開で番号が継続する（再利用しない）ことの統合

    @MainActor
    func testReopenedProjectContinuesNumbering() throws {
        var doc = ProjectDocument.empty(mode: .single)
        doc.annotations = [makeAnnotation("A1"), makeAnnotation("A2")]
        doc.annotationSeq = 3 // A3 を作って削除した履歴を持つプロジェクト

        let data = try JSONEncoder().encode(doc)
        let reopened = try JSONDecoder().decode(ProjectDocument.self, from: data)

        let vm = ProjectViewModel()
        vm.project = reopened
        XCTAssertEqual(vm.nextAnnotationID(), "A4", "再開後も削除済み A3 を再利用せず A4 から継続する")
    }

    // MARK: - helper

    private func makeAnnotation(_ id: String) -> Annotation {
        Annotation(
            id: id, type: .layout, mode: .single,
            targetRect: RectValue(x: 0, y: 0, width: 10, height: 10),
            beforeRect: nil, afterRect: nil, callout: nil,
            instruction: "", before: nil, after: nil,
            priority: .medium, classification: nil,
            doNotChange: false, tags: [], status: .confirmed
        )
    }
}
