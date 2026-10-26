import XCTest
import CoreGraphics
import ImageIO
@testable import PatchLens

/// Conformance Pass の手動上書き永続化と conformance.md スナップショット構造。
///
/// - overrideVerdict（source=.human）が save → open ラウンドトリップで生き残ること。
/// - conformance.md が A1/A2 キーで安定構造を持つこと（昇順・verdict/source/ratio 行）。
final class ConformanceOverridePersistenceTests: XCTestCase {

    func testPendingConformanceResult_IsRejectedAfterInputsOrHumanVerdictsChange() {
        var snapshot = ProjectDocument.empty(mode: .single)
        snapshot.images = [ImageAsset(
            id: "source", role: .source, path: "/synthetic/source.png",
            width: 32, height: 32, scale: 1, alignmentOffset: nil
        )]
        snapshot.verifyImageRef = ImageAsset(
            id: "verify", role: .source, path: "/synthetic/verify.png",
            width: 32, height: 32, scale: 1, alignmentOffset: nil
        )
        snapshot.annotations = [Annotation(
            id: "A1", type: .layout, mode: .single,
            targetRect: RectValue(x: 0, y: 0, width: 32, height: 32),
            beforeRect: nil, afterRect: nil, callout: nil, instruction: "Change the color",
            before: nil, after: nil, priority: .medium, classification: nil,
            doNotChange: false, tags: [], status: .confirmed
        )]
        XCTAssertTrue(ConformancePassRunner.canApplyResult(from: snapshot, to: snapshot))

        let changes: [(String, (inout ProjectDocument) -> Void)] = [
            ("baseline replacement", { $0.images[0].path = "/synthetic/replacement.png" }),
            ("verify replacement", { $0.verifyImageRef = nil }),
            ("annotation edit with same ID", { $0.annotations[0].doNotChange = true }),
            ("annotation exclusion", { $0.annotations[0].status = .ignored }),
            ("annotation deletion", { $0.annotations = [] }),
            ("mode change", { $0.mode = .beforeAfter }),
            ("round change", { $0.round += 1 }),
            ("human override", {
                $0.verdicts = [ConformanceVerdict(
                    annotationID: "A1", verdict: .satisfied, changedPixelRatio: 0, source: .human
                )]
            })
        ]
        for (description, change) in changes {
            var current = snapshot
            change(&current)
            XCTAssertFalse(ConformancePassRunner.canApplyResult(from: snapshot, to: current), description)
        }

        var renamed = snapshot
        renamed.title = "Renamed project"
        XCTAssertTrue(ConformancePassRunner.canApplyResult(from: snapshot, to: renamed),
                      "metadata changes do not invalidate pixel grading")
    }

    @MainActor
    func testFollowUpRound_VariantsModeIsUnavailableAndDoesNotMutate() {
        let vm = ProjectViewModel(featureFlags: flags(on: true))
        vm.project.mode = .variants
        vm.project.verifyImageRef = ImageAsset(
            id: "verify", role: .source, path: "/synthetic/verify.png",
            width: 32, height: 32, scale: 1, alignmentOffset: nil
        )
        vm.project.verdicts = [ConformanceVerdict(
            annotationID: "A1", verdict: .violated, changedPixelRatio: 0, source: .auto
        )]
        let before = vm.project
        XCTAssertFalse(vm.canStartFollowUpRound)
        vm.startFollowUpRound()
        XCTAssertEqual(vm.project, before)
    }

    @MainActor
    func testImportVerifyImage_ClearsPreviousVerdictsThroughoutUndoHistory() async throws {
        let directory = try tempDir()
        defer { try? FileManager.default.removeItem(at: directory) }
        let imageURL = directory.appendingPathComponent("verify.png")
        let context = try XCTUnwrap(CGContext(
            data: nil, width: 16, height: 16, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        let image = try XCTUnwrap(context.makeImage())
        let destination = try XCTUnwrap(CGImageDestinationCreateWithURL(
            imageURL as CFURL, "public.png" as CFString, 1, nil
        ))
        CGImageDestinationAddImage(destination, image, nil)
        XCTAssertTrue(CGImageDestinationFinalize(destination))

        let vm = ProjectViewModel(featureFlags: flags(on: true))
        vm.project.verdicts = [ConformanceVerdict(
            annotationID: "A1", verdict: .violated, changedPixelRatio: 0, source: .auto
        )]
        vm.project.title = "Edited title"
        try await vm.importVerifyImage(at: imageURL)
        XCTAssertTrue(vm.project.verdicts.isEmpty)
        XCTAssertNotNil(vm.project.verifyImageRef)
        vm.undo()
        XCTAssertTrue(vm.project.verdicts.isEmpty, "undo must not revive verdicts for the replaced screenshot")
        XCTAssertNotNil(vm.project.verifyImageRef)
    }

    private func flags(on: Bool) -> FeatureFlags {
        let suite = UserDefaults(suiteName: "conformance-override-\(UUID().uuidString)")!
        suite.set(on, forKey: FeatureFlags.Key.conformancePass)
        return FeatureFlags(defaults: suite)
    }

    private func tempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("conformance-rt-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    // MARK: - overrideVerdict survives save/load with source=.human

    @MainActor
    func testOverrideVerdict_SurvivesSaveOpenRoundTrip_AsHuman() throws {
        let vm = ProjectViewModel(featureFlags: flags(on: true))
        // 既存の auto verdict を置く（上書き対象）。
        vm.project.verdicts = [
            ConformanceVerdict(annotationID: "A1", verdict: .unclear,
                               changedPixelRatio: 0.05, source: .auto)
        ]

        // ユーザーが A1 を satisfied に上書き（auto→human）し、未知 A2 を violated で追加。
        vm.overrideVerdict(annotationID: "A1", to: .satisfied)
        vm.overrideVerdict(annotationID: "A2", to: .violated)

        XCTAssertEqual(vm.verdict(for: "A1")?.source, .human)
        XCTAssertEqual(vm.verdict(for: "A1")?.verdict, .satisfied)

        let dir = try tempDir().appendingPathComponent("p.patchlens", isDirectory: true)
        try vm.saveProject(to: dir)

        let reopened = ProjectViewModel(featureFlags: flags(on: true))
        try reopened.openProject(at: dir)

        XCTAssertEqual(reopened.project.verdicts.count, 2,
                       "both verdicts must survive the round-trip")
        let a1 = reopened.verdict(for: "A1")
        XCTAssertEqual(a1?.verdict, .satisfied)
        XCTAssertEqual(a1?.source, .human,
                       "GUARDRAIL: a human override must NOT silently revert to .auto on reload")
        XCTAssertEqual(reopened.verdict(for: "A2")?.verdict, .violated)
        XCTAssertEqual(reopened.verdict(for: "A2")?.source, .human)
    }

    // MARK: - overrideVerdict ignores non-action notes

    /// note に手動 satisfied を付けると、次ラウンドで doNotChange 制約へ昇格してしまう。
    @MainActor
    func testOverrideVerdict_OnNote_IsNoOp() {
        let vm = ProjectViewModel(featureFlags: flags(on: true))
        vm.project.annotations = [Annotation(
            id: "A1", type: .note, mode: .single,
            targetRect: RectValue(x: 0, y: 0, width: 20, height: 20),
            beforeRect: nil, afterRect: nil, callout: nil, instruction: "Context only.",
            before: nil, after: nil, priority: .low, classification: nil,
            doNotChange: false, tags: [], status: .confirmed
        )]

        vm.overrideVerdict(annotationID: "A1", to: .satisfied)

        XCTAssertTrue(vm.project.verdicts.isEmpty, "a non-action note must not receive a verdict")
    }

    // MARK: - runConformancePass error path: no verify image

    @MainActor
    func testRunConformancePass_WithoutVerifyImage_Throws() async {
        let vm = ProjectViewModel(featureFlags: flags(on: true))
        // verifyImageRef 未設定・画像未ロード → 採点不能で throw。
        do {
            try await vm.runConformancePass()
            XCTFail("runConformancePass must throw when no verify image is available")
        } catch {
            // 期待どおり throw。verdicts は空のまま。
            XCTAssertTrue(vm.project.verdicts.isEmpty)
        }
    }

    // MARK: - flag OFF: override is a no-op (does not mutate verdicts)

    @MainActor
    func testOverrideVerdict_FlagOff_IsNoOp() {
        let vm = ProjectViewModel(featureFlags: flags(on: false))
        vm.overrideVerdict(annotationID: "A1", to: .violated)
        XCTAssertTrue(vm.project.verdicts.isEmpty,
                      "with the feature flag OFF, overrideVerdict must not mutate state")
    }

    // MARK: - conformance.md snapshot structure (A1/A2-keyed, sorted)

    func testConformanceMarkdown_SnapshotStructure() {
        var project = ProjectDocument.empty()
        // 意図的に逆順で投入し、レンダラの昇順安定化を検証する。
        project.verdicts = [
            ConformanceVerdict(annotationID: "A2", verdict: .violated,
                               changedPixelRatio: 0.42, source: .human),
            ConformanceVerdict(annotationID: "A1", verdict: .satisfied,
                               changedPixelRatio: 0.33, source: .auto)
        ]

        let md = MarkdownRenderer().renderConformance(project: project)

        // A1 が A2 より先に現れる（昇順安定）。
        guard let a1Range = md.range(of: "## A1"), let a2Range = md.range(of: "## A2") else {
            return XCTFail("both A1 and A2 sections must be present")
        }
        XCTAssertTrue(a1Range.lowerBound < a2Range.lowerBound,
                      "sections must be sorted ascending by annotation id (A1 before A2)")

        XCTAssertTrue(md.contains("# Conformance Report"))
        XCTAssertTrue(md.contains("- Verdict: satisfied"))
        XCTAssertTrue(md.contains("- Verdict: violated"))
        XCTAssertTrue(md.contains("- Source: auto"))
        XCTAssertTrue(md.contains("- Source: human"))
        // ratio はパーセント整数で出る（0.33 → 33%）。
        XCTAssertTrue(md.contains("- Changed pixels: 33%"),
                      "changedPixelRatio must render as a rounded percent")
    }

    func testConformanceMarkdown_EmptyVerdicts_HasSafeHeader() {
        let project = ProjectDocument.empty()
        let md = MarkdownRenderer().renderConformance(project: project)
        XCTAssertTrue(md.contains("# Conformance Report"))
        XCTAssertTrue(md.contains("_(no verdicts)_"),
                      "empty verdicts must still produce a safe placeholder body")
    }
}
