import XCTest
@testable import PatchLens

/// ProjectDocument の screenName / preparedBy フィールドの後方互換デコードおよび
/// ラウンドトリップを検証するテスト（docs/spec/10）。
final class ProjectDocumentMetadataTests: XCTestCase {

    // MARK: - Backward compatibility: old JSON without screenName / preparedBy

    func testDecode_OldJSON_MissingMetadataFields_DefaultsToEmpty() throws {
        // schemaVersion 1.0.0 以前（screenName / preparedBy キーなし）の project.json を模倣
        // screenName / preparedBy キーを意図的に省略した旧プロジェクト相当の JSON
        let oldJSON = """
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

        XCTAssertEqual(decoded.screenName, "",
                       "screenName must default to empty string when absent in JSON")
        XCTAssertEqual(decoded.preparedBy, "",
                       "preparedBy must default to empty string when absent in JSON")
        XCTAssertEqual(decoded.title, "Legacy Project")
        XCTAssertEqual(decoded.goal, "Fix spacing")
    }

    // MARK: - Round-trip encode/decode preserves new fields

    func testRoundTrip_ScreenNameAndPreparedBy_Preserved() throws {
        var project = ProjectDocument.empty()
        project.screenName = "HomeScreen"
        project.preparedBy = "Alice"

        let encoded = try JSONEncoder().encode(project)
        let decoded = try JSONDecoder().decode(ProjectDocument.self, from: encoded)

        XCTAssertEqual(decoded.screenName, "HomeScreen")
        XCTAssertEqual(decoded.preparedBy, "Alice")
        XCTAssertEqual(decoded.title, project.title)
        XCTAssertEqual(decoded.goal, project.goal)
    }

    func testRoundTrip_EmptyFields_Preserved() throws {
        let project = ProjectDocument.empty()
        XCTAssertEqual(project.screenName, "")
        XCTAssertEqual(project.preparedBy, "")

        let encoded = try JSONEncoder().encode(project)
        let decoded = try JSONDecoder().decode(ProjectDocument.self, from: encoded)

        XCTAssertEqual(decoded.screenName, "")
        XCTAssertEqual(decoded.preparedBy, "")
    }

    // MARK: - SheetRenderer still renders with screenName / preparedBy set

    func testSheetRenderer_WithMetadata_OutputWidthMatches() throws {
        let cs = CGColorSpace(name: CGColorSpace.sRGB)!
        let ctx = CGContext(
            data: nil, width: 800, height: 600,
            bitsPerComponent: 8, bytesPerRow: 0, space: cs,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        )!
        ctx.setFillColor(CGColor(red: 0.3, green: 0.6, blue: 0.9, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: 800, height: 600))
        let image = ctx.makeImage()!

        var project = ProjectDocument.empty()
        project.title = "Metadata Test"
        project.screenName = "DashboardView"
        project.preparedBy = "Bob"

        var config = ExportConfig.default
        config.outputWidth = 1440

        let screenshot = SheetRenderer.AnnotatedScreenshot(
            image: image,
            imageSize: CGSize(width: 800, height: 600)
        )

        let result = SheetRenderer().render(project: project, config: config, screenshot: screenshot)

        XCTAssertNotNil(result, "SheetRenderer must return non-nil image when screenName/preparedBy are set")
        // pixel width = round(outputWidth * outputScale); default outputScale=2.0 → 1440*2=2880
        let expectedWidth = Int((Double(config.outputWidth) * config.outputScale).rounded())
        XCTAssertEqual(result?.width, expectedWidth, "output pixel width must equal round(outputWidth * outputScale)")
        XCTAssertGreaterThan(result?.height ?? 0, 0)
    }
}
