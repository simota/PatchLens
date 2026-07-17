import XCTest
@testable import PatchLens

/// Redaction モデルの Codable ラウンドトリップおよび後方互換デコードを検証する（A・B）。
final class RedactionCodableTests: XCTestCase {

    // MARK: - A: Round-trip (encode → decode equality)

    func testRoundTrip_MultipleRedactions_Preserved() throws {
        var project = ProjectDocument.empty()
        project.redactions = [
            Redaction(id: "M1", rect: RectValue(x: 10, y: 20, width: 200, height: 80), style: .blur, radius: 12.0),
            Redaction(id: "M2", rect: RectValue(x: 300, y: 500, width: 60, height: 40), style: .blur, radius: 6.5),
        ]

        let data = try JSONEncoder().encode(project)
        let decoded = try JSONDecoder().decode(ProjectDocument.self, from: data)

        XCTAssertEqual(decoded.redactions, project.redactions,
                       "redactions must survive an encode → decode round-trip unchanged")
    }

    func testRoundTrip_VaryingRadius_Preserved() throws {
        var project = ProjectDocument.empty()
        project.redactions = [
            Redaction(id: "M1", rect: RectValue(x: 0, y: 0, width: 100, height: 50), style: .blur, radius: 1.0),
            Redaction(id: "M2", rect: RectValue(x: 50, y: 100, width: 200, height: 300), style: .blur, radius: 99.9),
        ]

        let encoded = try JSONEncoder().encode(project)
        let decoded = try JSONDecoder().decode(ProjectDocument.self, from: encoded)

        XCTAssertEqual(decoded.redactions[0].radius, 1.0, accuracy: 0.001)
        XCTAssertEqual(decoded.redactions[1].radius, 99.9, accuracy: 0.001)
        XCTAssertEqual(decoded.redactions[0].id, "M1")
        XCTAssertEqual(decoded.redactions[1].rect.width, 200)
    }

    // MARK: - B: Backward compatibility — missing "redactions" key defaults to empty

    func testBackwardCompat_MissingRedactionsKey_DefaultsToEmpty() throws {
        // 旧 project.json（"redactions" キーなし）を模倣する。
        let oldJSON = """
        {
          "id": "550e8400-e29b-41d4-a716-446655440001",
          "schemaVersion": "1.0.0",
          "title": "Old Project",
          "goal": "Fix layout",
          "mode": "single",
          "images": [],
          "annotations": [],
          "diffGroups": [],
          "zoomInsets": [],
          "exportConfig": {
            "template": "codingAgentPatch",
            "outputWidth": 1440,
            "outputScale": 2.0,
            "includeMarkdown": true,
            "includeJSON": true,
            "includeSourceImages": true,
            "includeCoordinatesFooter": true,
            "includeZoomedDetails": true,
            "numberingStyle": "A1",
            "showGrid": false,
            "showLegend": true
          }
        }
        """.data(using: .utf8)!

        let decoded = try JSONDecoder().decode(ProjectDocument.self, from: oldJSON)

        XCTAssertEqual(decoded.redactions, [],
                       "redactions must default to empty when key is absent in JSON")
    }

    func testBackwardCompat_EncodeStripRedactionsKey_DefaultsToEmpty() throws {
        // encode して JSON 文字列から "redactions" キーを削除してから再 decode。
        var project = ProjectDocument.empty()
        project.redactions = [
            Redaction(id: "M1", rect: RectValue(x: 0, y: 0, width: 10, height: 10), style: .blur, radius: 8.0)
        ]

        let encoded = try JSONEncoder().encode(project)
        // JSON オブジェクトから "redactions" キーを確実に除去する（キー順序に依存しない）。
        var object = try XCTUnwrap(
            JSONSerialization.jsonObject(with: encoded) as? [String: Any]
        )
        object.removeValue(forKey: "redactions")
        let data = try JSONSerialization.data(withJSONObject: object)
        let decoded = try JSONDecoder().decode(ProjectDocument.self, from: data)

        XCTAssertEqual(decoded.redactions, [],
                       "redactions must fall back to [] when the key is stripped from encoded JSON")
    }
}
