import XCTest
@testable import PatchLens

/// Correspondence（画像跨ぎ対応・差異指示、docs/spec/17）の Codable 往復と後方互換のテスト。
final class CorrespondenceCodableTests: XCTestCase {

    private func endpoint(_ kind: ImageRef.Kind, _ value: String, _ rect: RectValue) -> CorrespondenceEndpoint {
        CorrespondenceEndpoint(imageRef: ImageRef(kind: kind, value: value), rect: rect)
    }

    func testCorrespondenceRoundTrip() throws {
        let c = Correspondence(
            id: "C1",
            reference: endpoint(.variant, "web", RectValue(x: 640, y: 120, width: 360, height: 48)),
            target: endpoint(.variant, "app", RectValue(x: 32, y: 900, width: 1106, height: 64)),
            parity: .missing,
            instruction: "Add the category filter chips to the App search bar to match Web.",
            priority: .high
        )

        let data = try JSONEncoder().encode(c)
        let decoded = try JSONDecoder().decode(Correspondence.self, from: data)

        XCTAssertEqual(c, decoded)
        XCTAssertEqual(decoded.reference.imageRef.value, "web")
        XCTAssertEqual(decoded.target.imageRef.kind, .variant)
        XCTAssertEqual(decoded.parity, .missing)
    }

    /// parity 種別ごとに humanInstruction が命令形で自由文を続ける。
    func testHumanInstructionByParity() {
        func make(_ parity: ParityKind, _ text: String) -> Correspondence {
            Correspondence(
                id: "C1",
                reference: endpoint(.variant, "web", RectValue(x: 0, y: 0, width: 1, height: 1)),
                target: endpoint(.variant, "app", RectValue(x: 0, y: 0, width: 1, height: 1)),
                parity: parity, instruction: text
            )
        }
        XCTAssertTrue(make(.missing, "Add chips.").humanInstruction.contains("is missing"))
        XCTAssertTrue(make(.mismatch, "").humanInstruction.contains("currently differ"))
        XCTAssertTrue(make(.extra, "Remove it.").humanInstruction.hasSuffix("Remove it."))
        XCTAssertTrue(make(.shouldMatch, "").humanInstruction.contains("Align"))
    }

    /// correspondences 欠落の旧プロジェクトは空配列で復元される（後方互換）。
    func testProjectWithoutCorrespondencesDecodesEmpty() throws {
        let project = ProjectDocument.empty()
        let data = try JSONEncoder().encode(project)
        // correspondences キーを取り除いた JSON を作り、デコードできることを確認。
        var obj = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        obj.removeValue(forKey: "correspondences")
        let stripped = try JSONSerialization.data(withJSONObject: obj)
        let decoded = try JSONDecoder().decode(ProjectDocument.self, from: stripped)
        XCTAssertTrue(decoded.correspondences.isEmpty)
    }

    func testProjectDocumentCarriesCorrespondences() throws {
        var project = ProjectDocument.empty(mode: .variants)
        project.correspondences = [
            Correspondence(
                id: "C1",
                reference: endpoint(.variant, "web", RectValue(x: 1, y: 2, width: 3, height: 4)),
                target: endpoint(.role, "source", RectValue(x: 5, y: 6, width: 7, height: 8)),
                parity: .shouldMatch,
                instruction: "Align."
            )
        ]
        let data = try JSONEncoder().encode(project)
        let decoded = try JSONDecoder().decode(ProjectDocument.self, from: data)
        XCTAssertEqual(decoded.correspondences.count, 1)
        XCTAssertEqual(decoded.correspondences.first?.target.imageRef.kind, .role)
    }
}
