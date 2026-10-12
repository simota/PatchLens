import XCTest
import CoreGraphics
@testable import PatchLens

/// 保存済みの構造化指示と、エージェント/レビュー用出力の情報一致を検証する。
final class ExportDataIntegrityTests: XCTestCase {
    private func annotation(id: String = "A9") -> Annotation {
        Annotation(id: id, type: .behavior, mode: .single,
                   targetRect: RectValue(x: 10, y: 20, width: 100, height: 40),
                   beforeRect: nil, afterRect: nil, callout: nil,
                   instruction: "Validate the form.", before: nil, after: nil,
                   priority: .high, classification: nil, doNotChange: false,
                   tags: [], status: .confirmed)
    }

    private func json(_ project: ProjectDocument) throws -> [String: Any] {
        let data = try JSONRenderer().render(project: project)
        return try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    func testBehaviorSpecSurvivesJSONAndBothMarkdownExports() throws {
        var project = ProjectDocument.empty()
        var change = annotation()
        change.behaviorSpec = BehaviorSpec(trigger: .submit, condition: "form invalid", action: "Show inline error")
        project.annotations = [change]

        let payload = try json(project)
        let changes = try XCTUnwrap(payload["annotations"] as? [[String: Any]])
        let behavior = try XCTUnwrap(changes.first?["behaviorSpec"] as? [String: Any])
        XCTAssertEqual(behavior["trigger"] as? String, "submit")
        XCTAssertEqual(behavior["condition"] as? String, "form invalid")
        XCTAssertEqual(behavior["action"] as? String, "Show inline error")
        let markdown = try MarkdownRenderer().render(project: project)
        XCTAssertTrue(markdown.contains("Trigger: submit"))
        XCTAssertTrue(markdown.contains("Condition: form invalid"))
        XCTAssertTrue(markdown.contains("Action: Show inline error"))
        let human = try HumanSummaryRenderer().render(project: project)
        XCTAssertTrue(human.contains("イベント：submit"))
        XCTAssertTrue(human.contains("条件：form invalid"))
        XCTAssertTrue(human.contains("動作：Show inline error"))
    }

    func testAbsentBehaviorSpecKeepsOptionalFieldOmitted() throws {
        var project = ProjectDocument.empty()
        project.annotations = [annotation()]
        let payload = try json(project)
        let changes = try XCTUnwrap(payload["annotations"] as? [[String: Any]])
        XCTAssertNil(changes.first?["behaviorSpec"])
        XCTAssertFalse(try MarkdownRenderer().render(project: project).contains("Trigger:"))
    }

    func testDirectiveRegionNoteAndExclusionsMatchExportedLabels() throws {
        var project = ProjectDocument.empty()
        project.annotations = [annotation(id: "A9"), annotation(id: "A12")]
        project.directives = [ProjectDirective(
            id: "D1", type: .restyle,
            appliesTo: DirectiveScope(scope: .region,
                                      regionRect: RectValue(x: 1.5, y: 2.5, width: 300, height: 200),
                                      componentClass: nil),
            excludes: ["A12"], note: "Preserve the original hierarchy.")]
        let payload = try json(project)
        let directives = try XCTUnwrap(payload["directives"] as? [[String: Any]])
        let directive = try XCTUnwrap(directives.first)
        XCTAssertEqual(directive["appliesTo"] as? String, "region", "Keep the existing string contract")
        XCTAssertEqual((directive["regionRect"] as? [String: Any])?["x"] as? Double, 1.5)
        XCTAssertEqual(directive["excludes"] as? [String], ["A2"])
        XCTAssertEqual(directive["note"] as? String, "Preserve the original hierarchy.")
        let markdown = try MarkdownRenderer().render(project: project)
        XCTAssertTrue(markdown.contains("(except A2)"))
        XCTAssertFalse(markdown.contains("(except A12)"))
        XCTAssertTrue(markdown.contains("Note: Preserve the original hierarchy."))
    }

    func testDuplicateVariantKeysDoNotCrashMarkdownRendering() throws {
        var project = ProjectDocument.empty(mode: .variants)
        project.images = ["First", "Latest"].map {
            ImageAsset(id: $0, role: .source, path: "", width: 100, height: 100,
                       scale: 1, alignmentOffset: nil, variant: VariantRef(key: "web", label: $0))
        }
        var change = annotation()
        change.mode = .variants
        change.variantRects = [VariantRect(variantKey: "web", rect: RectValue(x: 0, y: 0, width: 20, height: 20))]
        project.annotations = [change]
        let markdown = try MarkdownRenderer().render(project: project)
        XCTAssertTrue(markdown.contains("Applies to: Latest"))
    }

    func testBehaviorLinesNormalizeAllNewlineCharacters() throws {
        var project = ProjectDocument.empty()
        var change = annotation()
        change.behaviorSpec = BehaviorSpec(trigger: .click, condition: nil, action: "show\rerror\u{2028}then stop")
        project.annotations = [change]
        let markdown = try MarkdownRenderer().render(project: project)
        XCTAssertTrue(markdown.contains("Action: show error then stop"))
    }

    func testLargeNumericDeltasDoNotTrapOrLoseTheirValues() throws {
        var project = ProjectDocument.empty()
        var change = annotation()
        change.numericDelta = NumericDelta(property: "duration", beforeValue: 1e100,
                                           afterValue: -1e100, unit: "ms")
        project.annotations = [change]

        let markdown = try MarkdownRenderer().render(project: project)
        let human = try HumanSummaryRenderer().render(project: project)
        for output in [markdown, human] {
            XCTAssertTrue(output.contains("1e+100ms"))
            XCTAssertTrue(output.contains("-1e+100ms"))
        }
    }

    func testReadmeListsOnlySuccessfulHumanReadableArtifacts() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        // ディレクトリを置いて PNG の書き込みだけを失敗させる。
        try FileManager.default.createDirectory(
            at: directory.appendingPathComponent("human_annotated.png"), withIntermediateDirectories: true)
        var config = ExportConfig.default
        config.outputWidth = 600
        config.includeHumanReadable = true
        let result = try await ExportRenderer().exportPackage(project: .empty(), config: config, to: directory)
        XCTAssertNotNil(result.humanReadableError)
        XCTAssertNotNil(result.humanSummaryPath)
        XCTAssertNil(result.humanAnnotatedImagePath)
        let readme = try String(contentsOf: result.readmePath, encoding: .utf8)
        XCTAssertTrue(readme.contains("human_summary.md"))
        XCTAssertFalse(readme.contains("human_annotated.png"))
    }
}
