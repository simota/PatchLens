import XCTest
import CoreGraphics
@testable import PatchLens

/// 人間向け診断の最小カバレッジ（docs/spec/18 §LLM Readability Diagnostics）。
/// 既存 9 章 Diagnostics は不変であることも合わせて検証する。
final class ReadabilityDiagnosticsHumanReadableTests: XCTestCase {

    // MARK: - Helpers

    private var defaultOnConfig: ExportConfig {
        var c = ExportConfig.default
        c.includeHumanReadable = true
        return c
    }
    private var defaultOffConfig: ExportConfig {
        var c = ExportConfig.default
        c.includeHumanReadable = false
        return c
    }

    // MARK: - OFF: no new diagnostics

    func testOffMatchesLegacyRunExactly() {
        var project = ProjectDocument.empty()
        project.title = "ASCII Only"
        project.goal = ""
        project.annotations = [
            Annotation(
                id: "A1", type: .copy, mode: .single,
                targetRect: nil, beforeRect: nil, afterRect: nil, callout: nil,
                instruction: "English only body.",
                before: nil, after: nil, priority: .high,
                classification: nil, doNotChange: false, tags: [], status: .confirmed
            )
        ]

        let legacy = ReadabilityDiagnostics().run(on: project)
        let off = ReadabilityDiagnostics().run(on: project, config: defaultOffConfig)
        XCTAssertEqual(legacy.map { $0.code }, off.map { $0.code },
                       "OFF パスは既存 1-arg run と完全同一の診断集合を返す")
        XCTAssertFalse(off.contains { $0.code == "empty-human-summary" },
                       "OFF パスでは人間向け診断は出ない")
    }

    // MARK: - empty-human-summary

    func testNoConfirmedAnnotationsTriggersEmptyHumanSummary() {
        var project = ProjectDocument.empty()
        project.title = "No Confirmed"
        project.goal = "日本語の目的文"
        project.annotations = []

        let diagnostics = ReadabilityDiagnostics().run(on: project, config: defaultOnConfig)
        XCTAssertTrue(diagnostics.contains { $0.code == "empty-human-summary" })
    }

    func testCorrespondenceSuppressesEmptyHumanSummary() {
        var project = ProjectDocument.empty()
        project.title = "Correspondence Only"
        project.goal = "日本語の目的文"
        project.annotations = []
        project.correspondences = [
            Correspondence(
                id: "C1",
                reference: CorrespondenceEndpoint(
                    imageRef: ImageRef(kind: .variant, value: "web"),
                    rect: RectValue(x: 0, y: 0, width: 100, height: 100)
                ),
                target: CorrespondenceEndpoint(
                    imageRef: ImageRef(kind: .variant, value: "app"),
                    rect: RectValue(x: 0, y: 0, width: 100, height: 100)
                ),
                parity: .mismatch,
                instruction: "WEB版のようにAPP版でも4つの画像が表示されるべき"
            )
        ]

        let diagnostics = ReadabilityDiagnostics().run(on: project, config: defaultOnConfig)
        XCTAssertFalse(diagnostics.contains { $0.code == "empty-human-summary" },
                       "correspondence は instructions.md / human_summary.md に出力される実コンテンツのため、空サマリ警告でブロックしない")
    }

    func testDirectiveOnlySummaryIsNotReportedAsEmpty() throws {
        var project = ProjectDocument.empty()
        project.directives = [ProjectDirective(id: "D1", type: .restyle, note: "余白を統一する")]

        let summary = try HumanSummaryRenderer().render(project: project)
        XCTAssertTrue(summary.contains("### 全体のデザイン方針"))
        XCTAssertTrue(summary.contains("余白を統一する"))
        let diagnostics = ReadabilityDiagnostics().run(on: project, config: defaultOnConfig)
        XCTAssertFalse(diagnostics.contains { $0.code == "empty-human-summary" },
                       "全体方針だけでも human_summary.md に実コンテンツを出力する")
    }
}
