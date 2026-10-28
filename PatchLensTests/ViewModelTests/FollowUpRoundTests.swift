import XCTest
import CoreGraphics
@testable import PatchLens

/// Conformance-Driven Re-Request（収束ループ）の薄い縦スライス。
///
/// - `startFollowUpRound()` が satisfied→doNotChange 昇格・残差繰り越し・round++・
///   verifyImage→source 昇格・verdict クリアを正しく行うこと。
/// - `canStartFollowUpRound` のゲート（flag / mode / 検証像 / 残差有無）。
/// - round 状態が save→open ラウンドトリップで生き残ること（schema 後方互換）。
/// - instructions.md が round==1 では byte 不変、round>1 で Follow-up ヘッダを出すこと。
final class FollowUpRoundTests: XCTestCase {

    // MARK: - Helpers

    private func flags(on: Bool) -> FeatureFlags {
        let suite = UserDefaults(suiteName: "followup-\(UUID().uuidString)")!
        suite.set(on, forKey: FeatureFlags.Key.conformancePass)
        return FeatureFlags(defaults: suite)
    }

    private func change(_ id: String) -> Annotation {
        Annotation(
            id: id, type: .spacing, mode: .single,
            targetRect: RectValue(x: 0, y: 0, width: 10, height: 10),
            beforeRect: nil, afterRect: nil, callout: nil,
            instruction: "Change \(id).", before: nil, after: nil,
            priority: .medium, classification: nil, doNotChange: false,
            tags: [], status: .confirmed
        )
    }

    private func dummyVerifyAsset() -> ImageAsset {
        ImageAsset(id: "verify", role: .source, path: "/tmp/nonexistent-verify.png",
                   width: 100, height: 100, scale: 1.0, alignmentOffset: nil)
    }

    private func tempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("followup-rt-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    // MARK: - Core transition

    /// 保存する residualIDs も出力と同じ numeric-aware 順にする（辞書順だと A10 が A2 より前）。
    @MainActor
    func testStartFollowUpRound_StoresResidualIDsInNumericOrder() {
        let vm = ProjectViewModel(featureFlags: flags(on: true))
        vm.project.annotations = [change("A2"), change("A10")]
        vm.project.verdicts = [
            ConformanceVerdict(annotationID: "A10", verdict: .violated, changedPixelRatio: 0, source: .auto),
            ConformanceVerdict(annotationID: "A2", verdict: .unclear, changedPixelRatio: 0.05, source: .auto)
        ]
        vm.project.verifyImageRef = dummyVerifyAsset()

        vm.startFollowUpRound()

        XCTAssertEqual(vm.project.roundHistory.first?.residualIDs, ["A2", "A10"])
    }

    @MainActor
    func testStartFollowUpRound_PromotesSatisfied_CarriesResidual_AdvancesRound() {
        let vm = ProjectViewModel(featureFlags: flags(on: true))
        vm.project.annotations = [change("A1"), change("A2"), change("A3")]
        vm.project.verdicts = [
            ConformanceVerdict(annotationID: "A1", verdict: .satisfied, changedPixelRatio: 0.3, source: .auto),
            ConformanceVerdict(annotationID: "A2", verdict: .violated, changedPixelRatio: 0.0, source: .auto),
            ConformanceVerdict(annotationID: "A3", verdict: .unclear, changedPixelRatio: 0.05, source: .auto)
        ]
        vm.project.verifyImageRef = dummyVerifyAsset()

        vm.startFollowUpRound()

        // round 前進・verdict と検証像クリア。
        XCTAssertEqual(vm.project.round, 2)
        XCTAssertTrue(vm.project.verdicts.isEmpty)
        XCTAssertNil(vm.project.verifyImageRef)

        // 履歴スナップショット。
        XCTAssertEqual(vm.project.roundHistory.count, 1)
        let snap = vm.project.roundHistory[0]
        XCTAssertEqual(snap.round, 1)
        XCTAssertEqual(snap.resolvedCount, 1)
        XCTAssertEqual(snap.residualIDs, ["A2", "A3"], "violated+unclear は昇順で繰り越す")

        // satisfied のみ doNotChange へ昇格（回帰防止）。残差は change のまま。
        func a(_ id: String) -> Annotation { vm.project.annotations.first { $0.id == id }! }
        XCTAssertTrue(a("A1").doNotChange, "satisfied は doNotChange 制約へ昇格する")
        XCTAssertEqual(a("A1").constraintReason, .other)
        XCTAssertFalse(a("A2").doNotChange, "violated は change のまま残差繰り越し")
        XCTAssertFalse(a("A3").doNotChange, "unclear は change のまま残差繰り越し")

        // verify 像が source へ昇格（asset が images に入る）。
        XCTAssertTrue(vm.project.images.contains { $0.role == .source && $0.id == "verify" })
    }

    // MARK: - Gating

    @MainActor
    func testCanStartFollowUpRound_Gating() {
        // flag OFF → 常に false。
        let off = ProjectViewModel(featureFlags: flags(on: false))
        off.project.verifyImageRef = dummyVerifyAsset()
        off.project.verdicts = [ConformanceVerdict(annotationID: "A1", verdict: .violated, changedPixelRatio: 0, source: .auto)]
        XCTAssertFalse(off.canStartFollowUpRound)

        // flag ON だが検証像なし → false。
        let noImage = ProjectViewModel(featureFlags: flags(on: true))
        noImage.project.verdicts = [ConformanceVerdict(annotationID: "A1", verdict: .violated, changedPixelRatio: 0, source: .auto)]
        XCTAssertFalse(noImage.canStartFollowUpRound)

        // flag ON・検証像あり・だが残差なし（全 satisfied）→ false。
        let allDone = ProjectViewModel(featureFlags: flags(on: true))
        allDone.project.verifyImageRef = dummyVerifyAsset()
        allDone.project.verdicts = [ConformanceVerdict(annotationID: "A1", verdict: .satisfied, changedPixelRatio: 0.3, source: .auto)]
        XCTAssertFalse(allDone.canStartFollowUpRound)

        // flag ON・検証像あり・残差あり → true。
        let ready = ProjectViewModel(featureFlags: flags(on: true))
        ready.project.verifyImageRef = dummyVerifyAsset()
        ready.project.verdicts = [ConformanceVerdict(annotationID: "A1", verdict: .violated, changedPixelRatio: 0, source: .auto)]
        XCTAssertTrue(ready.canStartFollowUpRound)
    }

    @MainActor
    func testStartFollowUpRound_FlagOff_IsNoOp() {
        let vm = ProjectViewModel(featureFlags: flags(on: false))
        vm.project.annotations = [change("A1")]
        vm.project.verdicts = [ConformanceVerdict(annotationID: "A1", verdict: .violated, changedPixelRatio: 0, source: .auto)]
        vm.project.verifyImageRef = dummyVerifyAsset()

        vm.startFollowUpRound()

        XCTAssertEqual(vm.project.round, 1, "flag OFF では収束ループは何もしない")
        XCTAssertEqual(vm.project.verdicts.count, 1)
        XCTAssertTrue(vm.project.roundHistory.isEmpty)
    }

    // MARK: - Persistence (schema backward-compat)

    @MainActor
    func testRoundState_SurvivesSaveOpenRoundTrip() throws {
        let vm = ProjectViewModel(featureFlags: flags(on: true))
        vm.project.round = 3
        vm.project.roundHistory = [
            ConformanceRound(round: 1, verdicts: [], resolvedCount: 2, residualIDs: ["A3"]),
            ConformanceRound(round: 2, verdicts: [], resolvedCount: 1, residualIDs: [])
        ]

        let dir = try tempDir().appendingPathComponent("p.patchlens", isDirectory: true)
        try vm.saveProject(to: dir)

        let reopened = ProjectViewModel(featureFlags: flags(on: true))
        try reopened.openProject(at: dir)

        XCTAssertEqual(reopened.project.round, 3)
        XCTAssertEqual(reopened.project.roundHistory.count, 2)
        XCTAssertEqual(reopened.project.roundHistory[0].resolvedCount, 2)
        XCTAssertEqual(reopened.project.roundHistory[0].residualIDs, ["A3"])
    }

    func testDecode_PreV110File_DefaultsRoundTo1() throws {
        // round / roundHistory を持たない旧ファイル相当の JSON。
        let json = """
        {
          "id": "\(UUID().uuidString)",
          "schemaVersion": "1.0.0",
          "title": "Old", "goal": "", "mode": "single",
          "images": [], "annotations": [], "diffGroups": [],
          "zoomInsets": [], "relations": [], "directives": [],
          "verdicts": [],
          "exportConfig": \(String(data: try JSONEncoder().encode(ExportConfig.default), encoding: .utf8)!)
        }
        """
        let doc = try JSONDecoder().decode(ProjectDocument.self, from: Data(json.utf8))
        XCTAssertEqual(doc.round, 1, "pre-1.1.0 ファイルは round 不在 → 1 にフォールバック")
        XCTAssertTrue(doc.roundHistory.isEmpty)
    }

    // MARK: - Markdown header (byte-stable round 1, follow-up header round 2+)

    func testMarkdown_Round1_HasNoFollowUpHeader() throws {
        var project = ProjectDocument.empty()
        project.goal = "Initial request"
        let md = try MarkdownRenderer().render(project: project, imageSize: CGSize(width: 100, height: 100))
        XCTAssertFalse(md.contains("Follow-up Request"),
                       "round==1（初回）では Follow-up ヘッダを出さない（既存出力 byte 不変）")
    }

    func testMarkdown_Round2_HasFollowUpHeaderWithResidual() throws {
        var project = ProjectDocument.empty()
        project.goal = "Converge"
        project.round = 2
        project.annotations = ["A1", "A2", "A3"].map(followUpAnnotation)
        project.roundHistory = [
            ConformanceRound(round: 1, verdicts: [], resolvedCount: 2, residualIDs: ["A2", "A3"])
        ]
        let md = try MarkdownRenderer().render(project: project, imageSize: CGSize(width: 100, height: 100))
        XCTAssertTrue(md.contains("## Follow-up Request (Round 2)"))
        XCTAssertTrue(md.contains("Carried over from the previous round: A2, A3."), "前ラウンドの残差 ID を明示する")
    }

    func testMarkdown_Round2_MarksResidualOfDeletedAnnotationAsRemoved() throws {
        var project = ProjectDocument.empty()
        project.round = 2
        // A1 を削除した後: 内部 ID A2 は表示ラベル A1 に繰り上がり、A1 は削除済みの残差になる。
        project.annotations = ["A2"].map(followUpAnnotation)
        project.roundHistory = [
            ConformanceRound(round: 1, verdicts: [], resolvedCount: 0, residualIDs: ["A2", "A1"])
        ]
        let md = try MarkdownRenderer().render(project: project, imageSize: CGSize(width: 100, height: 100))
        XCTAssertTrue(md.contains("Carried over from the previous round: A1 (removed), A1."),
                      "削除済み注釈の内部 ID を生存注釈の表示ラベルと区別する（spec/15 §ラウンド履歴の参照）")
    }

    private func followUpAnnotation(_ id: String) -> Annotation {
        Annotation(
            id: id, type: .layout, mode: .single,
            targetRect: RectValue(x: 0, y: 0, width: 10, height: 10), beforeRect: nil, afterRect: nil, callout: nil,
            instruction: "Synthetic follow-up fixture", before: nil, after: nil,
            priority: .medium, classification: nil, doNotChange: false, tags: [], status: .confirmed
        )
    }

    // MARK: - beforeAfter mode

    @MainActor
    func testBeforeAfterMode_PromotesVerifyToBefore_KeepsAfterTarget() {
        let vm = ProjectViewModel(featureFlags: flags(on: true))
        vm.project = ProjectDocument.empty(mode: .beforeAfter)
        vm.project.images = [
            ImageAsset(id: "before-1", role: .before, path: "/tmp/nope-before.png",
                       width: 100, height: 100, scale: 1.0, alignmentOffset: nil),
            ImageAsset(id: "after-1", role: .after, path: "/tmp/nope-after.png",
                       width: 100, height: 100, scale: 1.0, alignmentOffset: nil)
        ]
        vm.project.annotations = [change("A1")]
        vm.project.verdicts = [ConformanceVerdict(annotationID: "A1", verdict: .violated, changedPixelRatio: 0, source: .auto)]
        vm.project.verifyImageRef = ImageAsset(id: "verify-1", role: .after, path: "/tmp/nope-verify.png",
                                               width: 100, height: 100, scale: 1.0, alignmentOffset: nil)

        XCTAssertTrue(vm.canStartFollowUpRound, "beforeAfter でも収束ループは可能")
        vm.startFollowUpRound()

        XCTAssertEqual(vm.project.round, 2)
        // verify が新 before（現状）に昇格、古い before は置換。
        XCTAssertEqual(vm.project.images.filter { $0.role == .before }.count, 1)
        XCTAssertEqual(vm.project.images.first { $0.role == .before }?.id, "verify-1",
                       "beforeAfter では verify が新しい before になる")
        // after 目標は不変。
        XCTAssertEqual(vm.project.images.first { $0.role == .after }?.id, "after-1",
                       "after 目標は据え置く")
    }

    @MainActor
    func testBeforeAfterFollowUpClearsOldDiffGroupsAndUndoRestoresTheOriginalPair() {
        let vm = ProjectViewModel(project: .empty(mode: .beforeAfter), featureFlags: flags(on: true))
        let rect = RectValue(x: 0, y: 0, width: 10, height: 10)
        vm.project.images = [
            ImageAsset(id: "before", role: .before, path: "/synthetic/before.png",
                       width: 100, height: 100, scale: 1, alignmentOffset: nil),
            ImageAsset(id: "after", role: .after, path: "/synthetic/after.png",
                       width: 100, height: 100, scale: 1, alignmentOffset: nil)
        ]
        vm.project.annotations = ["A1", "A2"].map { id in
            var annotation = change(id)
            annotation.mode = .beforeAfter
            annotation.targetRect = nil
            annotation.beforeRect = rect
            annotation.afterRect = rect
            return annotation
        }
        vm.project.annotationSeq = 2
        vm.project.diffGroups = [AnnotationStatus.candidate, .confirmed, .ignored].enumerated().map { index, status in
            DiffGroup(id: "D\(index + 1)", status: status, beforeRect: rect, afterRect: rect,
                      diffPixels: 100, classification: "changed", confidence: 1)
        }
        vm.project.verifyImageRef = dummyVerifyAsset()
        vm.project.verdicts = [
            ConformanceVerdict(annotationID: "A1", verdict: .satisfied, changedPixelRatio: 0, source: .auto),
            ConformanceVerdict(annotationID: "A2", verdict: .violated, changedPixelRatio: 0.3, source: .human)
        ]
        vm.commitUndoCheckpoint()
        let original = vm.project

        vm.startFollowUpRound()

        XCTAssertEqual(vm.project.images.first { $0.role == .before }?.id, "verify")
        XCTAssertEqual(vm.project.images.first { $0.role == .after }, original.images.first { $0.role == .after })
        XCTAssertTrue(vm.project.diffGroups.isEmpty, "旧画像対の候補・採用・除外状態は新 before に持ち越さない")
        XCTAssertEqual(vm.project.roundHistory.last?.verdicts, original.verdicts,
                       "制約への昇格で現在の判定が失効しても、昇格前の全判定を履歴に記録する")
        XCTAssertEqual(vm.project.roundHistory.last?.resolvedCount, 1)
        XCTAssertEqual(vm.project.roundHistory.last?.residualIDs, ["A2"])
        XCTAssertTrue(vm.project.annotations[0].doNotChange)
        let followUp = vm.project

        vm.undo()
        XCTAssertEqual(vm.project, original, "Undo は旧 before と旧候補・判定を一緒に復元する")
        vm.redo()
        XCTAssertEqual(vm.project, followUp)
        XCTAssertTrue(vm.project.diffGroups.isEmpty)
    }

    // MARK: - Re-projection moves ALL source-coordinate geometry together

    /// 確信できるアライメントでの再投影は、注釈 rect だけでなく描画実体（callout / pathPoints）・
    /// ZoomInset 切り出し・Redaction・source を指す Correspondence エンドポイントも同じ delta で
    /// 平行移動する（bbox だけ動かすとデータが壊れる: moveAnnotation と同じ不変条件）。
    @MainActor
    func testReprojectGeometry_OffsetsCalloutPathZoomRedactionCorrespondence() {
        let vm = ProjectViewModel(featureFlags: flags(on: true))
        var ann = change("A1")
        ann.targetRect = RectValue(x: 10, y: 20, width: 30, height: 40)
        ann.callout = Callout(
            labelPosition: PointValue(x: 1, y: 2),
            arrowStart: PointValue(x: 3, y: 4),
            arrowEnd: PointValue(x: 5, y: 6)
        )
        ann.pathPoints = [PointValue(x: 7, y: 8), PointValue(x: 9, y: 10)]
        vm.project.annotations = [ann]
        vm.project.zoomInsets = [
            ZoomInset(id: "Z1", annotationId: "A1", title: "",
                      beforeCropRect: RectValue(x: 11, y: 12, width: 5, height: 5),
                      afterCropRect: RectValue(x: 13, y: 14, width: 5, height: 5),
                      variantCropRects: nil, magnification: 2.5, caption: nil)
        ]
        vm.project.redactions = [
            Redaction(id: "M1", rect: RectValue(x: 15, y: 16, width: 5, height: 5),
                      style: .blur, radius: 12)
        ]
        let sourceRef = ImageRef(kind: .role, value: "source")
        let otherRef = ImageRef(kind: .variant, value: "v1")
        vm.project.correspondences = [
            Correspondence(
                id: "C1",
                reference: CorrespondenceEndpoint(imageRef: sourceRef, rect: RectValue(x: 17, y: 18, width: 5, height: 5)),
                target: CorrespondenceEndpoint(imageRef: otherRef, rect: RectValue(x: 19, y: 20, width: 5, height: 5)),
                parity: .mismatch, instruction: ""
            )
        ]

        // offset=(-3,-5) → 新座標は −offset = (+3,+5) 平行移動（confidence は採点可能下限以上）。
        vm.reprojectGeometryIfConfident(
            AlignmentResult(offset: PointValue(x: -3, y: -5), scale: 1.0, confidence: 0.9)
        )

        let moved = vm.project.annotations[0]
        XCTAssertEqual(moved.targetRect, RectValue(x: 13, y: 25, width: 30, height: 40))
        XCTAssertEqual(moved.callout?.labelPosition, PointValue(x: 4, y: 7), "callout も bbox と一緒に動く")
        XCTAssertEqual(moved.callout?.arrowStart, PointValue(x: 6, y: 9))
        XCTAssertEqual(moved.callout?.arrowEnd, PointValue(x: 8, y: 11))
        XCTAssertEqual(moved.pathPoints, [PointValue(x: 10, y: 13), PointValue(x: 12, y: 15)],
                       "freehand の点列も bbox と一緒に動く")
        XCTAssertEqual(vm.project.zoomInsets[0].beforeCropRect, RectValue(x: 14, y: 17, width: 5, height: 5))
        XCTAssertEqual(vm.project.zoomInsets[0].afterCropRect, RectValue(x: 16, y: 19, width: 5, height: 5))
        XCTAssertEqual(vm.project.redactions[0].rect, RectValue(x: 18, y: 21, width: 5, height: 5))
        XCTAssertEqual(vm.project.correspondences[0].reference.rect, RectValue(x: 20, y: 23, width: 5, height: 5),
                       "source を指すエンドポイントは動く")
        XCTAssertEqual(vm.project.correspondences[0].target.rect, RectValue(x: 19, y: 20, width: 5, height: 5),
                       "source 以外を指すエンドポイントは据え置く")
    }

    /// 密度比 m ≠ 1（Retina の verify）では、平行移動に加えて寸法・移動量・マスク半径も m 倍する。
    /// 平行移動だけだと、昇格後の 2× source 上で注釈が 1× 座標のまま別の要素を指す。
    @MainActor
    func testReprojectGeometry_ScalesGeometryForDensityRatio() {
        let vm = ProjectViewModel(featureFlags: flags(on: true))
        var ann = change("A1")
        ann.targetRect = RectValue(x: 10, y: 20, width: 30, height: 40)
        ann.destinationRect = RectValue(x: 110, y: 20, width: 30, height: 40)
        ann.moveDelta = MoveDelta(dx: 100, dy: 0)
        ann.pathPoints = [PointValue(x: 7, y: 8)]
        vm.project.annotations = [ann]
        vm.project.redactions = [
            Redaction(id: "M1", rect: RectValue(x: 15, y: 16, width: 5, height: 5),
                      style: .blur, radius: 12)
        ]

        var directive = ProjectDirective(id: "D1", type: .modernize)
        directive.appliesTo = DirectiveScope(scope: .region,
                                             regionRect: RectValue(x: 1, y: 2, width: 3, height: 4),
                                             componentClass: nil)
        vm.project.directives = [directive]

        vm.reprojectGeometryIfConfident(
            AlignmentResult(offset: PointValue(x: -3, y: -5), scale: 2.0, confidence: 0.9)
        )

        let moved = vm.project.annotations[0]
        XCTAssertEqual(moved.targetRect, RectValue(x: 26, y: 50, width: 60, height: 80))
        XCTAssertEqual(moved.destinationRect, RectValue(x: 226, y: 50, width: 60, height: 80))
        XCTAssertEqual(moved.moveDelta, MoveDelta(dx: 200, dy: 0))
        XCTAssertEqual(moved.pathPoints, [PointValue(x: 20, y: 26)])
        XCTAssertEqual(vm.project.redactions[0].rect, RectValue(x: 36, y: 42, width: 10, height: 10))
        XCTAssertEqual(vm.project.redactions[0].radius, 24)
        XCTAssertEqual(vm.project.directives[0].appliesTo.regionRect, RectValue(x: 8, y: 14, width: 6, height: 8))
    }

    /// 低 confidence のアライメントでは何も動かさない（据え置きフォールバック）。
    @MainActor
    func testReprojectGeometry_LowConfidence_IsNoOp() {
        let vm = ProjectViewModel(featureFlags: flags(on: true))
        var ann = change("A1")
        ann.targetRect = RectValue(x: 10, y: 20, width: 30, height: 40)
        vm.project.annotations = [ann]

        vm.reprojectGeometryIfConfident(
            AlignmentResult(offset: PointValue(x: -3, y: -5), scale: 1.0, confidence: 0.1)
        )

        XCTAssertEqual(vm.project.annotations[0].targetRect, RectValue(x: 10, y: 20, width: 30, height: 40))
    }

    // MARK: - Re-projection fallback (no reliable alignment → rects preserved)

    @MainActor
    func testSingleMode_RectsPreserved_WhenAlignmentUnavailable() {
        let vm = ProjectViewModel(featureFlags: flags(on: true))
        let rect = RectValue(x: 5, y: 7, width: 20, height: 30)
        var ann = change("A1")
        ann.targetRect = rect
        vm.project.annotations = [ann]
        vm.project.verdicts = [ConformanceVerdict(annotationID: "A1", verdict: .violated, changedPixelRatio: 0, source: .auto)]
        vm.project.verifyImageRef = dummyVerifyAsset()   // 実体ファイルなし → アライメント推定不能

        vm.startFollowUpRound()

        let moved = vm.project.annotations.first { $0.id == "A1" }!
        XCTAssertEqual(moved.targetRect, rect,
                       "アライメント不能時は rect を据え置く（同寸再スクショ前提のフォールバック）")
    }

    // MARK: - Visibility of the loop (Route Bar Verify step / promoted IDs)

    /// 昇格は help テキストでしか見えなかった。次ラウンドの採点前に、Do Not Change になった ID と
    /// 繰り越した ID を名指しする。元から制約だった注釈は「now Do Not Change」に含めても事実と矛盾しない。
    @MainActor
    func testFollowUpRoundSummary_NamesPromotedAndCarriedIDs() {
        let vm = ProjectViewModel(featureFlags: flags(on: true))
        vm.project.annotations = [change("A1"), change("A2"), change("A3")]
        vm.project.verdicts = [
            ConformanceVerdict(annotationID: "A1", verdict: .satisfied, changedPixelRatio: 0.3, source: .auto),
            ConformanceVerdict(annotationID: "A2", verdict: .violated, changedPixelRatio: 0.0, source: .auto),
            ConformanceVerdict(annotationID: "A3", verdict: .satisfied, changedPixelRatio: 0.3, source: .auto)
        ]
        vm.project.verifyImageRef = dummyVerifyAsset()
        XCTAssertNil(vm.followUpRoundSummary, "Round 1 の採点中は直前ラウンドが無い")

        vm.startFollowUpRound()

        XCTAssertEqual(vm.followUpRoundSummary, "Round 2 — A1, A3 now Do Not Change · A2 carried forward")

        // 次ラウンドを採点したら、roundSummary が現ラウンドを語る。
        vm.project.verdicts = [ConformanceVerdict(annotationID: "A2", verdict: .satisfied, changedPixelRatio: 0.3, source: .auto)]
        XCTAssertNil(vm.followUpRoundSummary)
    }

    /// 昇格後に利用者が Do Not Change を外した注釈は、名指ししない。
    @MainActor
    func testFollowUpRoundSummary_OmitsIDsUnlockedByUser() {
        let vm = ProjectViewModel(featureFlags: flags(on: true))
        vm.project.annotations = [change("A1"), change("A2")]
        vm.project.verdicts = [
            ConformanceVerdict(annotationID: "A1", verdict: .satisfied, changedPixelRatio: 0.3, source: .auto),
            ConformanceVerdict(annotationID: "A2", verdict: .unclear, changedPixelRatio: 0.05, source: .auto)
        ]
        vm.project.verifyImageRef = dummyVerifyAsset()
        vm.startFollowUpRound()

        vm.updateDoNotChange(false, for: "A1")

        XCTAssertEqual(vm.followUpRoundSummary, "Round 2 — A2 carried forward")
    }

    /// Verify 段は書き出す前に current にしない。書き出し済み・検証像あり・verdict ありのどれかで到達可能。
    @MainActor
    func testIsReadyToVerify_FollowsExportAndRound() {
        let vm = ProjectViewModel(featureFlags: flags(on: true))
        vm.project.annotations = [change("A1")]
        XCTAssertFalse(vm.isReadyToVerify, "書き出し前")

        vm.lastExportMarker = (vm.documentGeneration, vm.project.round)
        XCTAssertTrue(vm.isReadyToVerify, "現ラウンドを書き出し済み")

        vm.project.verdicts = [ConformanceVerdict(annotationID: "A1", verdict: .violated, changedPixelRatio: 0, source: .auto)]
        vm.project.verifyImageRef = dummyVerifyAsset()
        vm.startFollowUpRound()
        XCTAssertFalse(vm.isReadyToVerify, "Round 2 はまだ書き出していない")

        let off = ProjectViewModel(featureFlags: flags(on: false))
        off.lastExportMarker = (off.documentGeneration, off.project.round)
        XCTAssertFalse(off.isReadyToVerify, "Conformance Pass が無効なら Verify 段を出さない")
    }

    @MainActor
    func testVerdictCounts() {
        let vm = ProjectViewModel(featureFlags: flags(on: true))
        vm.project.verdicts = [
            ConformanceVerdict(annotationID: "A1", verdict: .satisfied, changedPixelRatio: 0.3, source: .auto),
            ConformanceVerdict(annotationID: "A2", verdict: .satisfied, changedPixelRatio: 0.3, source: .human),
            ConformanceVerdict(annotationID: "A3", verdict: .violated, changedPixelRatio: 0, source: .auto),
            ConformanceVerdict(annotationID: "A4", verdict: .unclear, changedPixelRatio: 0.05, source: .auto)
        ]
        let counts = vm.verdictCounts
        XCTAssertEqual(counts.satisfied, 2)
        XCTAssertEqual(counts.violated, 1)
        XCTAssertEqual(counts.unclear, 1)
    }
}
