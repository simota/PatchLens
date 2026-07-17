import XCTest
@testable import PatchLens

/// ExportConfig.OutputQuality のプリセット適用・Codable 往復・後方互換テスト。
final class ExportConfigQualityTests: XCTestCase {

    // MARK: - preset mapping

    func testPreset_Standard() {
        let preset = ExportConfig.OutputQuality.preset(for: .standard)
        XCTAssertEqual(preset.outputWidth, 2000)
        XCTAssertEqual(preset.outputScale, 1.0, accuracy: 0.001)
    }

    func testPreset_High() {
        let preset = ExportConfig.OutputQuality.preset(for: .high)
        XCTAssertEqual(preset.outputWidth, 2600)
        XCTAssertEqual(preset.outputScale, 2.0, accuracy: 0.001)
    }

    func testPreset_Ultra() {
        let preset = ExportConfig.OutputQuality.preset(for: .ultra)
        XCTAssertEqual(preset.outputWidth, 3200)
        XCTAssertEqual(preset.outputScale, 3.0, accuracy: 0.001)
    }

    // MARK: - applyQuality

    func testApplyQuality_Standard_SetsWidthAndScale() {
        var config = ExportConfig.default
        config.applyQuality(.standard)
        XCTAssertEqual(config.quality, .standard)
        XCTAssertEqual(config.outputWidth, 2000)
        XCTAssertEqual(config.outputScale, 1.0, accuracy: 0.001)
    }

    func testApplyQuality_High_SetsWidthAndScale() {
        var config = ExportConfig.default
        config.applyQuality(.high)
        XCTAssertEqual(config.quality, .high)
        XCTAssertEqual(config.outputWidth, 2600)
        XCTAssertEqual(config.outputScale, 2.0, accuracy: 0.001)
    }

    func testApplyQuality_Ultra_SetsWidthAndScale() {
        var config = ExportConfig.default
        config.applyQuality(.ultra)
        XCTAssertEqual(config.quality, .ultra)
        XCTAssertEqual(config.outputWidth, 3200)
        XCTAssertEqual(config.outputScale, 3.0, accuracy: 0.001)
    }

    // MARK: - Codable round-trip

    func testExportConfig_RoundTrip_WithQuality() throws {
        var config = ExportConfig.default
        config.applyQuality(.ultra)

        let data = try JSONEncoder().encode(config)
        let decoded = try JSONDecoder().decode(ExportConfig.self, from: data)

        XCTAssertEqual(decoded.quality, .ultra)
        XCTAssertEqual(decoded.outputWidth, 3200)
        XCTAssertEqual(decoded.outputScale, 3.0, accuracy: 0.001)
        XCTAssertEqual(decoded, config)
    }

    // MARK: - Backward compatibility: old JSON without `quality` → .high

    func testDecodeOldJSON_WithoutQuality_DefaultsToHigh() throws {
        let oldJSON = """
        {
          "template": "codingAgentPatch",
          "outputWidth": 2000,
          "outputScale": 2.0,
          "includeSourceImages": true,
          "includeZoomedDetails": true,
          "showLegend": true
        }
        """.data(using: .utf8)!

        let config = try JSONDecoder().decode(ExportConfig.self, from: oldJSON)

        XCTAssertEqual(config.quality, .high,
                       "Old JSON without 'quality' key must decode to .high for backward compatibility")
        XCTAssertEqual(config.outputWidth, 2000)
        XCTAssertEqual(config.outputScale, 2.0, accuracy: 0.001)
    }

    // MARK: - Backward compatibility: old JSON with now-removed dead flags still decodes

    func testDecodeOldJSON_WithRemovedDeadFlags_StillDecodes() throws {
        // includeMarkdown / includeJSON / includeCoordinatesFooter / showGrid / numberingStyle
        // were removed as dead flags (nothing consumed them). JSONDecoder ignores unknown keys,
        // so old project.json files written before the removal must still decode without error.
        let oldJSON = """
        {
          "template": "codingAgentPatch",
          "quality": "high",
          "outputWidth": 2600,
          "outputScale": 2.0,
          "includeMarkdown": true,
          "includeJSON": true,
          "includeSourceImages": true,
          "includeCoordinatesFooter": true,
          "includeZoomedDetails": true,
          "numberingStyle": "A1",
          "showGrid": false,
          "showLegend": true,
          "includeHumanReadable": true
        }
        """.data(using: .utf8)!

        let config = try JSONDecoder().decode(ExportConfig.self, from: oldJSON)

        XCTAssertEqual(config.template, .codingAgentPatch)
        XCTAssertEqual(config.quality, .high)
        XCTAssertEqual(config.outputWidth, 2600)
        XCTAssertTrue(config.includeSourceImages)
        XCTAssertTrue(config.includeZoomedDetails)
        XCTAssertTrue(config.showLegend)
        XCTAssertTrue(config.includeHumanReadable)
    }

    // MARK: - Encode output no longer contains the 5 removed dead flags

    func testEncode_DoesNotContainRemovedDeadFlagKeys() throws {
        let config = ExportConfig.default
        let data = try JSONEncoder().encode(config)
        let object = try JSONSerialization.jsonObject(with: data) as? [String: Any] ?? [:]
        let keys = Set(object.keys)

        for removedKey in ["includeMarkdown", "includeJSON", "includeCoordinatesFooter",
                           "showGrid", "numberingStyle"] {
            XCTAssertFalse(keys.contains(removedKey),
                           "'\(removedKey)' was removed as a dead flag and must not reappear in encoded output")
        }
    }

    // MARK: - default preset consistency

    func testDefault_QualityIsHigh_MatchesHighPreset() {
        let config = ExportConfig.default
        XCTAssertEqual(config.quality, .high)
        let preset = ExportConfig.OutputQuality.preset(for: .high)
        XCTAssertEqual(config.outputWidth, preset.outputWidth)
        XCTAssertEqual(config.outputScale, preset.outputScale, accuracy: 0.001)
    }
}
