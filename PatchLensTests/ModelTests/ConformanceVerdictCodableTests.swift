import XCTest
@testable import PatchLens

/// Conformance Pass フィールド（verifyImageRef / verdicts）の
/// 後方互換デコードとラウンドトリップを検証する（relations パターンと同等）。
final class ConformanceVerdictCodableTests: XCTestCase {

    // MARK: - Backward compatibility: legacy JSON without the new fields

    func testDecode_LegacyJSON_MissingConformanceFields_DefaultsEmpty() throws {
        // verifyImageRef / verdicts キーを持たない旧 project.json 相当。
        let legacyJSON = """
        {
          "id": "550e8400-e29b-41d4-a716-446655440000",
          "schemaVersion": "1.0.0",
          "title": "Legacy Project",
          "goal": "Fix spacing",
          "mode": "single",
          "images": [],
          "annotations": [],
          "diffGroups": [],
          "zoomInsets": [],
          "relations": [],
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

        let decoded = try JSONDecoder().decode(ProjectDocument.self, from: legacyJSON)

        XCTAssertNil(decoded.verifyImageRef,
                     "verifyImageRef must default to nil when absent in JSON")
        XCTAssertEqual(decoded.verdicts, [],
                       "verdicts must default to empty array when absent in JSON")
    }

    // MARK: - Round-trip preserves verdicts + verifyImageRef

    func testRoundTrip_ConformanceFields_Preserved() throws {
        var project = ProjectDocument.empty()
        project.verifyImageRef = ImageAsset(
            id: "verify", role: .after, path: "/tmp/verify.png",
            width: 800, height: 600, scale: 1,
            alignmentOffset: PointValue(x: 4, y: -3)
        )
        project.verdicts = [
            ConformanceVerdict(annotationID: "A1", verdict: .satisfied,
                               changedPixelRatio: 0.42, source: .auto),
            ConformanceVerdict(annotationID: "A2", verdict: .violated,
                               changedPixelRatio: 0.001, source: .auto),
            ConformanceVerdict(annotationID: "A3", verdict: .unclear,
                               changedPixelRatio: 0.08, source: .human)
        ]

        let encoded = try JSONEncoder().encode(project)
        let decoded = try JSONDecoder().decode(ProjectDocument.self, from: encoded)

        XCTAssertEqual(decoded.verifyImageRef, project.verifyImageRef)
        XCTAssertEqual(decoded.verdicts, project.verdicts)
        XCTAssertEqual(decoded.verdicts.count, 3)
        XCTAssertEqual(decoded.verdicts[1].verdict, .violated)
        XCTAssertEqual(decoded.verdicts[2].source, .human)
    }

    func testEmptyProject_HasNoConformanceState() throws {
        let project = ProjectDocument.empty()
        XCTAssertNil(project.verifyImageRef)
        XCTAssertTrue(project.verdicts.isEmpty)
    }

    /// 画面の表示名は rawValue と別に持ち、保存・出力の rawValue は変えない。
    func testVerdictDisplayName_IsReadableAndKeepsRawValue() {
        XCTAssertEqual(Verdict.satisfied.displayName, "Satisfied")
        XCTAssertEqual(Verdict.violated.displayName, "Violated")
        XCTAssertEqual(Verdict.unclear.displayName, "Unclear")
        XCTAssertEqual([Verdict.satisfied, .violated, .unclear].map(\.rawValue), ["satisfied", "violated", "unclear"])
    }
}
