import Foundation
import CoreGraphics
import ImageIO

// MARK: - Conformance Pass（flag-gated, Conformance Pass フェーズ4）
extension ProjectViewModel {
    /// `conformancePass` フラグが ON か。UI のゲートに使う。
    var conformancePassEnabled: Bool { featureFlags.conformancePass }

    /// 現在のドキュメントで Conformance Pass を実行できるか。variants モードは未対応
    /// （docs/spec/16。全パネルが role=.source のため baseline が任意のパネルに解決され、
    /// 誤った採点結果を書き込んでしまう）。UI 表示と実行の両方をこれでゲートする。
    var conformancePassAvailable: Bool { featureFlags.conformancePass && project.mode != .variants }

    /// Verify パネルの Run 可否・結果一覧・手動上書きが扱う採点対象（CLI と同じ規則を共有）。
    var gradableConformanceAnnotations: [Annotation] { ConformancePassRunner.gradableAnnotations(in: project) }

    /// 採点の baseline 画像。single=修正前 source、beforeAfter=期待 after。
    /// ロール選択は CLI と共有（`ConformancePassRunner.baselineRole`）。
    private var conformanceBaselineImage: CGImage? {
        guard let role = ConformancePassRunner.baselineRole(for: project.mode) else { return nil }
        return image(for: role)
    }

    /// 検証画像（post-fix スクショ）を取り込み、`verifyImageRef` に記録する。
    /// フラグ OFF のときは何もしない（既存挙動を変えない）。
    func importVerifyImage(at url: URL) async throws {
        guard conformancePassAvailable else { return }
        let generation = documentGeneration
        let result = try await imageImportService.loadImage(at: url)
        guard generation == documentGeneration, conformancePassAvailable else { return }
        var asset = result.asset
        asset.role = project.mode == .beforeAfter ? .after : .source
        applyImageImport { document in
            document.verifyImageRef = asset
            document.verdicts = []
        }
        verifyImageCache = result.image
    }

    /// Conformance Pass を実行する: AlignmentEstimator → ConformanceEngine。
    /// 結果を `project.verdicts` へ書き込む。フラグ OFF / 画像未準備では何もしない。
    ///
    /// - Parameter manualOffset: 自動アライメントが不安定な場合にユーザーがドラッグで指定した
    ///   手動オフセット（Image Coordinate, 画像 px 相当）。`.zero` のときは自動推定のみ使用。
    ///   非ゼロの場合は自動推定の `offset` をこの値で上書きする（アライメント fallback）。
    ///   scale と confidence の扱いは `ConformancePassRunner.applyingManualOffset` を参照。
    func runConformancePass(manualOffset: CGPoint = .zero) async throws {
        guard conformancePassAvailable else { return }
        guard let baseline = conformanceBaselineImage,
              let verify = verifyImage() else {
            throw PatchLensError.diffFailed
        }

        // 登録と採点は同じ入力スナップショットを使う。await 中の編集を混ぜない。
        let generation = documentGeneration
        let imageRevision = imageImportGeneration
        let projectAtStart = project

        // NCC 全探索は重い同期計算なので main actor から降ろす（UI フリーズ防止）。
        // 推定そのものは CLI と共有する ConformancePassRunner.estimateAlignment を呼ぶ
        // （同一の AlignmentEstimator 既定設定 = バイト単位で同一の登録結果）。
        var alignment = try await Task.detached(priority: .userInitiated) {
            try ConformancePassRunner.estimateAlignment(baseline: baseline, verify: verify)
        }.value
        // 手動オフセット fallback: 非ゼロのときは自動推定の offset を上書きする。
        // 信頼できない推定の scale は使わない（偽 violated を防ぐ）。
        if manualOffset != .zero {
            alignment = ConformancePassRunner.applyingManualOffset(
                PointValue(x: manualOffset.x, y: manualOffset.y),
                to: alignment,
                baselineSize: CGSize(width: baseline.width, height: baseline.height),
                verifySize: CGSize(width: verify.width, height: verify.height)
            )
        }

        // 採点コア（確定済み注釈の絞り込み + ConformanceEngine）も CLI と共有する。
        let verdicts = try await ConformancePassRunner.grade(
            project: projectAtStart, baseline: baseline, verify: verify, alignment: alignment
        )
        // baseline 差し替え・同じ ID の注釈編集・手動判定も旧結果を無効にする。
        guard conformancePassAvailable, generation == documentGeneration,
              imageRevision == imageImportGeneration,
              ConformancePassRunner.canApplyResult(from: projectAtStart, to: project) else { return }
        project.verdicts = verdicts
    }

    /// ユーザーによる verdict 手動上書き（source=.human）。既存があれば置換、無ければ追加する。
    /// 採点対象外の注釈（非アクションの note）には verdict を作らない。満足判定は次ラウンドで
    /// doNotChange 昇格に使われるため、note が制約へ変わってしまう。
    func overrideVerdict(annotationID: String, to verdict: Verdict) {
        guard featureFlags.conformancePass,
              project.annotations.first(where: { $0.id == annotationID }).map(ConformanceEngine.isGradable) ?? true
        else { return }
        if let index = project.verdicts.firstIndex(where: { $0.annotationID == annotationID }) {
            project.verdicts[index].verdict = verdict
            project.verdicts[index].source = .human
        } else {
            project.verdicts.append(ConformanceVerdict(
                annotationID: annotationID, verdict: verdict,
                changedPixelRatio: 0, source: .human
            ))
        }
    }

    /// 検証画像 CGImage を返す。キャッシュ優先、無ければ `verifyImageRef.path` から読む。
    func verifyImage() -> CGImage? {
        if let cached = verifyImageCache { return cached }
        guard let asset = project.verifyImageRef else { return nil }
        let url = URL(fileURLWithPath: asset.path)
        guard FileManager.default.fileExists(atPath: url.path),
              let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else {
            return nil
        }
        verifyImageCache = image
        return image
    }

    /// 指定注釈の現在の verdict（無ければ nil）。Verify UI のチップ描画に使う。
    func verdict(for annotationID: String) -> ConformanceVerdict? {
        project.verdicts.first { $0.annotationID == annotationID }
    }

    // MARK: - Conformance-Driven Re-Request（収束ループ）

    /// 次ラウンド依頼を開始できるか。flag ON + 検証像あり + 未解決(violated/unclear)が1件以上 + round に空きがある。
    /// single / beforeAfter の両モードに対応。すべて満たすときだけ Verify UI に「次ラウンドを生成」を出す。
    var canStartFollowUpRound: Bool {
        conformancePassAvailable
            && project.round < Int.max
            && project.verifyImageRef != nil
            && project.verdicts.contains { $0.verdict == .violated || $0.verdict == .unclear }
    }

    /// 現在のラウンドを書き出し済みか（Route Bar の Verify 段を current にできるか）。
    /// 検証像や verdict が既にあれば、再オープン後でも検収の途中として扱う。
    var isReadyToVerify: Bool {
        guard conformancePassAvailable else { return false }
        if project.verifyImageRef != nil || !project.verdicts.isEmpty { return true }
        guard let marker = lastExportMarker else { return false }
        return marker.generation == documentGeneration && marker.round == project.round
    }

    /// 現ラウンドの verdict 件数（Route Bar の Verify 段に添える）。
    var verdictCounts: (satisfied: Int, violated: Int, unclear: Int) {
        project.verdicts.reduce(into: (0, 0, 0)) { counts, verdict in
            switch verdict.verdict {
            case .satisfied: counts.0 += 1
            case .violated: counts.1 += 1
            case .unclear: counts.2 += 1
            }
        }
    }

    /// 直前ラウンドで Do Not Change になった注釈と、繰り越した注釈を ID で名指しする 1 行。
    /// 昇格は help テキストでしか見えなかったため、次ラウンドの採点前（verdicts が空）にここで示す。
    /// 採点後は roundSummary が現ラウンドを語る。
    var followUpRoundSummary: String? {
        guard project.verdicts.isEmpty,
              let last = project.roundHistory.last, last.round == project.round - 1 else { return nil }
        let doNotChangeIDs = Set(project.annotations.filter(\.doNotChange).map(\.id))
        let lockedIDs = VerifyContract.sortedAnnotationIDs(last.verdicts
            .filter { $0.verdict == .satisfied && doNotChangeIDs.contains($0.annotationID) }
            .map(\.annotationID))
        let labels: ([String]) -> String = { ids in
            ids.map { self.project.annotationDisplayLabel(for: $0) }.joined(separator: ", ")
        }
        var parts: [String] = []
        if !lockedIDs.isEmpty { parts.append("\(labels(lockedIDs)) now Do Not Change") }
        if !last.residualIDs.isEmpty { parts.append("\(labels(last.residualIDs)) carried forward") }
        guard !parts.isEmpty else { return nil }
        return "Round \(project.round) — " + parts.joined(separator: " · ")
    }

    /// 現ラウンドの解決/残差サマリ。出力ヘッダ・UI に使う human-readable な 1 行。
    var roundSummary: String {
        let total = project.verdicts.count
        let resolved = project.verdicts.filter { $0.verdict == .satisfied }.count
        return "Round \(project.round) — \(resolved) of \(total) resolved, \(total - resolved) carried forward"
    }

    /// Conformance verdict を起点に次ラウンドへ収束させる（flag ON のみ）。single / beforeAfter 両対応。
    ///
    /// - `satisfied` の注釈は `doNotChange` 制約へ昇格し回帰を防ぐ（"今正しくなった所を壊すな"）。
    /// - `violated` / `unclear` は残差として change のまま繰り越す。
    /// - 現ラウンドを `roundHistory` にスナップショットし、round++、verdicts/verifyImage をクリアする。
    /// - 画像昇格はモード依存:
    ///   - **single**: baseline=source。`verifyImageRef`（post-fix）を新 source へ昇格し、
    ///     NCC アライメントが信頼できる場合は全注釈 rect を新座標系へ再投影する（ずれ吸収）。
    ///   - **beforeAfter**: baseline=after（目標・不変）。verify を新 `before`（現状）へ昇格し、
    ///     after 目標へ残差を収束させる。rect は据え置く（after↔verify と before 座標系が
    ///     異なり再投影が信頼できないため）。
    /// 呼び出しは同期シグネチャのまま（VerifyPanelView のボタンから直接呼べる）。
    /// single モードで再投影用アライメント推定（NCC 全探索 = 重い同期計算）が必要な場合のみ、
    /// 内部で Task を起動して推定を main actor から降ろし、完了後に状態遷移を適用する
    /// （runConformancePass と同方針の UI フリーズ防止）。推定中にドキュメントや verify が
    /// 差し替わった場合は適用しない（stale 結果の書き戻し防止）。
    func startFollowUpRound() {
        guard conformancePassAvailable, project.round < Int.max else { return }
        guard !project.verdicts.isEmpty, let verifyAsset = project.verifyImageRef else { return }

        let promotedImage = verifyImage()

        // アライメント推定が要るのは single モードで旧 baseline と verify が両方揃うときだけ。
        guard project.mode == .single,
              let oldBaseline = image(for: .source),
              let verify = promotedImage else {
            // beforeAfter / variants / 画像未準備のフォールバックは推定不要なので同期適用する
            // （テスト・既存挙動どおり呼び出し直後に状態遷移が完了する）。
            applyFollowUpRound(verifyAsset: verifyAsset, promotedImage: promotedImage, alignment: nil)
            return
        }

        // NCC 全探索は重い同期計算なので main actor から降ろす（UI フリーズ防止）。
        let generation = documentGeneration
        let imageRevision = imageImportGeneration
        let baselineAssetAtStart = project.images.first { $0.role == .source }
        let roundAtStart = project.round
        Task {
            // 推定失敗は「アライメント不能」として nil 扱い（rect 据え置きフォールバック）。
            let alignment = try? await Task.detached(priority: .userInitiated) {
                try ConformancePassRunner.estimateAlignment(baseline: oldBaseline, verify: verify)
            }.value
            // 推定中に New / Open でドキュメントが差し替わった・verify が差し替わった・
            // 既に別経路でラウンドが進んだ（verdicts クリア済み）場合は適用しない。
            // 適用本体は main actor 上で同期実行されるため、二重起動してもこのガードを
            // 先に通過した 1 回だけが適用される（適用が verifyImageRef を nil にする）。
            guard generation == self.documentGeneration,
                  imageRevision == self.imageImportGeneration,
                  self.conformancePassAvailable, self.project.mode == .single,
                  self.project.round == roundAtStart,
                  self.project.images.first(where: { $0.role == .source }) == baselineAssetAtStart,
                  self.project.verifyImageRef == verifyAsset else { return }
            self.applyFollowUpRound(verifyAsset: verifyAsset, promotedImage: verify, alignment: alignment)
        }
    }

    /// 収束ループの状態遷移本体。スナップショット → doNotChange 昇格 → 画像昇格（必要なら再投影）
    /// → round++ を main actor 上で途中 await なしの 1 トランザクションとして適用する。
    /// 集計は適用時点の `project.verdicts` で行う（アライメント推定待ちの間に手動 override
    /// され得るため、開始時のスナップショットではなく現在値を使う）。
    private func applyFollowUpRound(verifyAsset: ImageAsset, promotedImage: CGImage?, alignment: AlignmentResult?) {
        guard !project.verdicts.isEmpty, project.round < Int.max else { return }

        // 1. 現ラウンドをスナップショット（解決/残差の集計付き）。
        let resolvedCount = project.verdicts.filter { $0.verdict == .satisfied }.count
        // 保存値も出力と同じ numeric-aware 順（A2 → A10）にする（schema / spec 15）。
        let residualIDs = VerifyContract.sortedAnnotationIDs(project.verdicts
            .filter { $0.verdict == .violated || $0.verdict == .unclear }
            .map(\.annotationID))
        project.roundHistory.append(ConformanceRound(
            round: project.round,
            verdicts: project.verdicts,
            resolvedCount: resolvedCount,
            residualIDs: residualIDs
        ))

        // 2. satisfied の注釈を doNotChange 制約へ昇格(回帰防止)。
        let satisfiedIDs = Set(project.verdicts.filter { $0.verdict == .satisfied }.map(\.annotationID))
        for index in project.annotations.indices where satisfiedIDs.contains(project.annotations[index].id) {
            // 旧版が保存した note の verdict でも、非アクションの note は制約に変えない。
            guard !project.annotations[index].doNotChange,
                  ConformanceEngine.isGradable(project.annotations[index]) else { continue }
            project.annotations[index].doNotChange = true
            if project.annotations[index].constraintReason == nil {
                project.annotations[index].constraintReason = .other
            }
        }

        // 3. 画像昇格(モード依存)。
        var promoted = verifyAsset
        switch project.mode {
        case .single:
            // baseline=source。アライメントが信頼できれば全幾何を新座標系へ再投影してから source 差し替え。
            reprojectGeometryIfConfident(alignment)
            promoted.role = .source
            project.images.removeAll { $0.role == .source }
            project.images.append(promoted)
            imageCache[ImageAsset.Role.source.rawValue] = promotedImage
        case .beforeAfter:
            // baseline=after(目標・不変)。verify を新 before(現状)へ昇格。rect は据え置く。
            promoted.role = .before
            project.images.removeAll { $0.role == .before }
            project.images.append(promoted)
            imageCache[ImageAsset.Role.before.rawValue] = promotedImage
            // 差分候補と採用・除外状態は旧 before/after の組だけに有効。通常の画像取込みと
            // 同じく破棄し、新しい画像対へ引き継がない。旧候補はラウンド全体の Undo で戻る。
            project.diffGroups = []
        case .variants:
            // Conformance Pass は variants モード未対応(docs/spec/16)。画像昇格は行わない。
            break
        }

        // 4. 次ラウンドへ。verdict と検証像は次の採点までクリアする。
        project.round += 1
        project.verdicts = []
        project.verifyImageRef = nil
        verifyImageCache = nil
    }

    /// single モードの幾何再投影。旧 baseline(source)→verify の NCC アライメントが
    /// 信頼できる（confidence 十分）ときだけ、source 画像座標系に載っている**すべての幾何**を
    /// 新座標系（= verify）へ写す。rect（注釈・拡大・マスク・対応）だけでなく、描画実体
    /// （callout / pathPoints）も bbox と一緒に動かす（moveAnnotation と同じ不変条件:
    /// bbox だけ動かすと画面上の矢印・曲線は旧位置のままデータが壊れる）。
    /// 登録規約 baseline(x,y) ≡ verify(m·(x − offset.x), m·(y − offset.y)) をそのまま使う。
    /// 密度比 m ≠ 1（Retina の verify など）では寸法も m 倍にする。平行移動だけでは
    /// 昇格後の source（verify 実寸）と注釈の座標系が食い違い、次ラウンドの指示と採点が
    /// 別の要素を指すため。
    /// 信頼できない場合は何もしない（据え置き = 同寸再スクショ前提のフォールバック）。
    /// テストから直接検証できるよう internal（@testable 経由でのみ呼ぶこと）。
    func reprojectGeometryIfConfident(_ alignment: AlignmentResult?) {
        guard let alignment,
              AlignmentEstimator.isConfident(alignment),
              alignment.scale.isFinite, alignment.scale > 0,
              alignment.offset.x.isFinite, alignment.offset.y.isFinite else { return }
        let transform = GeometryReprojection(
            offsetX: alignment.offset.x,
            offsetY: alignment.offset.y,
            scale: CGFloat(alignment.scale)
        )
        guard !transform.isIdentity else { return }

        // 注釈: rect 系 + callout（矢印）+ pathPoints（freehand）+ 移動量。
        for index in project.annotations.indices {
            project.annotations[index].targetRect = transform.rectIfPresent(project.annotations[index].targetRect)
            project.annotations[index].beforeRect = transform.rectIfPresent(project.annotations[index].beforeRect)
            project.annotations[index].afterRect = transform.rectIfPresent(project.annotations[index].afterRect)
            project.annotations[index].destinationRect = transform.rectIfPresent(project.annotations[index].destinationRect)
            if let delta = project.annotations[index].moveDelta {
                // 移動元・移動先の中心差分なので、平行移動では不変、拡縮では m 倍になる。
                project.annotations[index].moveDelta = MoveDelta(dx: delta.dx * transform.scale,
                                                                 dy: delta.dy * transform.scale)
            }
            if var callout = project.annotations[index].callout {
                callout.labelPosition = transform.point(callout.labelPosition)
                callout.arrowStart = transform.point(callout.arrowStart)
                callout.arrowEnd = transform.point(callout.arrowEnd)
                project.annotations[index].callout = callout
            }
            if let points = project.annotations[index].pathPoints {
                project.annotations[index].pathPoints = points.map { transform.point($0) }
            }
        }

        // ZoomInset の切り出し矩形（single の格納先は afterCropRect だが、両方とも source 座標系）。
        for index in project.zoomInsets.indices {
            project.zoomInsets[index].beforeCropRect = transform.rectIfPresent(project.zoomInsets[index].beforeCropRect)
            project.zoomInsets[index].afterCropRect = transform.rectIfPresent(project.zoomInsets[index].afterCropRect)
        }

        // Redaction のマスク領域（Image Coordinate）。ぼかし・モザイクの強さも画素単位なので揃える。
        for index in project.redactions.indices {
            project.redactions[index].rect = transform.rect(project.redactions[index].rect)
            project.redactions[index].radius *= Double(transform.scale)
        }

        // 領域スコープのデザイン指示（appliesTo.regionRect）も source 画像座標。
        for index in project.directives.indices {
            project.directives[index].appliesTo.regionRect = transform.rectIfPresent(project.directives[index].appliesTo.regionRect)
        }

        // Correspondence のうち source 画像を指すエンドポイントのみ動かす
        // （他画像の座標系は今回の昇格で動いていない）。
        let sourceRef = ImageRef(kind: .role, value: ImageAsset.Role.source.rawValue)
        for index in project.correspondences.indices {
            if project.correspondences[index].reference.imageRef == sourceRef {
                project.correspondences[index].reference.rect = transform.rect(project.correspondences[index].reference.rect)
            }
            if project.correspondences[index].target.imageRef == sourceRef {
                project.correspondences[index].target.rect = transform.rect(project.correspondences[index].target.rect)
            }
        }
    }
}

/// 旧 source 座標 → 新 source（verify）座標の写像 `p' = m·(p − offset)`。
private struct GeometryReprojection {
    let offsetX: CGFloat
    let offsetY: CGFloat
    let scale: CGFloat

    var isIdentity: Bool { offsetX == 0 && offsetY == 0 && scale == 1 }

    func point(_ point: PointValue) -> PointValue {
        PointValue(x: scale * (point.x - offsetX), y: scale * (point.y - offsetY))
    }

    func rect(_ rect: RectValue) -> RectValue {
        RectValue(x: scale * (rect.x - offsetX), y: scale * (rect.y - offsetY),
                  width: scale * rect.width, height: scale * rect.height)
    }

    /// nil はそのまま nil。
    func rectIfPresent(_ rect: RectValue?) -> RectValue? {
        rect.map { self.rect($0) }
    }
}
