import XCTest
@testable import PatchLens

/// docs/spec/09 §LLM Readability Diagnostics の Small Text / Overlapping Callouts をロックダウンする。
/// どちらも config（outputWidth/outputScale）依存のため `run(on:config:)` 経由でのみ発火する。
final class ReadabilityDiagnosticsTextLayoutTests: XCTestCase {

    // MARK: - Helpers

    private func makeAnnotation(
        id: String,
        rect: RectValue?,
        destinationRect: RectValue? = nil,
        type: AnnotationType = .copy
    ) -> Annotation {
        Annotation(
            id: id, type: type, mode: .single,
            targetRect: rect, beforeRect: nil, afterRect: nil, callout: nil,
            instruction: "Change this", before: nil, after: nil, priority: .medium,
            classification: nil, doNotChange: false, tags: [], status: .confirmed,
            destinationRect: destinationRect
        )
    }

    private func makeProject(annotations: [Annotation], sourceWidth: Int = 1000, sourceHeight: Int = 1000) -> ProjectDocument {
        var project = ProjectDocument.empty()
        project.title = "Text layout"
        project.images = [
            ImageAsset(id: "src", role: .source, path: "/dev/null/src.png",
                       width: sourceWidth, height: sourceHeight, scale: 1, alignmentOffset: nil)
        ]
        project.annotations = annotations
        return project
    }

    private func codes(_ diagnostics: [ReadabilityDiagnostics.Diagnostic]) -> [String] {
        diagnostics.map { $0.code }
    }

    // MARK: - small-text (warning)

    func testSmallText_FiresWhenOutputWidthIsTiny() {
        let project = makeProject(annotations: [makeAnnotation(id: "A1", rect: RectValue(x: 10, y: 10, width: 40, height: 40))])
        let config = ExportConfig(
            template: .codingAgentPatch, quality: .standard, outputWidth: 200, outputScale: 1.0,
            includeSourceImages: false, includeZoomedDetails: false, showLegend: true, includeHumanReadable: false
        )
        let diagnostics = ReadabilityDiagnostics().run(on: project, config: config)
        XCTAssertTrue(codes(diagnostics).contains("small-text"), "outputWidth=200 では文字が 14px を切るはず")
    }

    func testSmallText_DoesNotFireAtDefaultQuality() {
        let project = makeProject(annotations: [makeAnnotation(id: "A1", rect: RectValue(x: 10, y: 10, width: 40, height: 40))])
        let diagnostics = ReadabilityDiagnostics().run(on: project, config: .default)
        XCTAssertFalse(codes(diagnostics).contains("small-text"), "既定の high quality (2600x2.0) では文字は十分大きい")
    }

    func testSmallText_DoesNotFireWithNoConfirmedAnnotations() {
        let project = makeProject(annotations: [])
        let config = ExportConfig(
            template: .codingAgentPatch, quality: .standard, outputWidth: 200, outputScale: 1.0,
            includeSourceImages: false, includeZoomedDetails: false, showLegend: true, includeHumanReadable: false
        )
        let diagnostics = ReadabilityDiagnostics().run(on: project, config: config)
        XCTAssertFalse(codes(diagnostics).contains("small-text"), "確定注釈が無ければ Small Text は評価対象がない")
    }

    // MARK: - overlapping-callouts (warning)

    func testOverlappingCallouts_FiresWhenBadgesShareTheSameAnchor() {
        let project = makeProject(annotations: [
            makeAnnotation(id: "A1", rect: RectValue(x: 0, y: 0, width: 50, height: 50)),
            makeAnnotation(id: "A2", rect: RectValue(x: 0, y: 0, width: 50, height: 50))
        ])
        let diagnostics = ReadabilityDiagnostics().run(on: project, config: .default)
        XCTAssertTrue(codes(diagnostics).contains("overlapping-callouts"), "同一原点の 2 バッジは衝突回避で避退させられるはず")
    }

    func testOverlappingCallouts_DoesNotFireWhenTargetsAreFarApart() {
        let project = makeProject(annotations: [
            makeAnnotation(id: "A1", rect: RectValue(x: 0, y: 0, width: 50, height: 50)),
            makeAnnotation(id: "A2", rect: RectValue(x: 900, y: 900, width: 50, height: 50))
        ])
        let diagnostics = ReadabilityDiagnostics().run(on: project, config: .default)
        XCTAssertFalse(codes(diagnostics).contains("overlapping-callouts"), "離れた領域のバッジは重ならないはず")
    }

    func testOverlappingCallouts_DoesNotFireWithSingleAnnotation() {
        let project = makeProject(annotations: [makeAnnotation(id: "A1", rect: RectValue(x: 0, y: 0, width: 50, height: 50))])
        let diagnostics = ReadabilityDiagnostics().run(on: project, config: .default)
        XCTAssertFalse(codes(diagnostics).contains("overlapping-callouts"), "バッジが 1 個なら衝突しようがない")
    }

    // MARK: - includeHumanReadable=false でも常に評価される

    func testTextLayoutDiagnostics_EvaluatedEvenWhenHumanReadableIsOff() {
        let project = makeProject(annotations: [
            makeAnnotation(id: "A1", rect: RectValue(x: 0, y: 0, width: 50, height: 50)),
            makeAnnotation(id: "A2", rect: RectValue(x: 0, y: 0, width: 50, height: 50))
        ])
        var config = ExportConfig.default
        config.includeHumanReadable = false
        let diagnostics = ReadabilityDiagnostics().run(on: project, config: config)
        XCTAssertTrue(codes(diagnostics).contains("overlapping-callouts"),
                       "テキストレイアウト診断は human-readable 専用ではないので OFF でも発火する")
    }
}
