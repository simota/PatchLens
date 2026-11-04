import Foundation
import CoreGraphics

/// Conformance Pass のアライメント推定 + 領域採点を束ねる共有オーケストレーション（docs/spec/15）。
///
/// GUI（`ProjectViewModel+Conformance.runConformancePass`）とヘッドレス `patchlens verify` CLI
/// （`HeadlessVerifyCLI`）は、どちらも必ずここを経由して `AlignmentEstimator` / `ConformanceEngine`
/// を呼ぶ。採点対象の絞り込み（`status == .confirmed`）と baseline ロール選択も含めて 1 箇所に
/// 集約することで、2 つの呼び出し経路がバイト単位で同一の採点結果を返すことを保証する
/// （「採点対象・パイプライン・ガードレールは GUI パスと同一」）。
enum ConformancePassRunner {

    /// mode ごとの baseline ロール。`single`→`.source`、`beforeAfter`→`.after`。
    /// `variants` は Conformance Pass 未対応（docs/spec/16: 全パネルが role=.source のため
    /// baseline が任意のパネルに解決され誤った採点になる）ため nil を返す。
    static func baselineRole(for mode: ProjectMode) -> ImageAsset.Role? {
        switch mode {
        case .single: return .source
        case .beforeAfter: return .after
        case .variants: return nil
        }
    }

    /// Verify パネルの結果一覧・手動上書き・Run の可否が数える採点対象（confirmed かつ採点可能な種別）。
    /// `grade` が `ConformanceEngine` に渡す集合（confirmed）から、エンジン自身が飛ばす note を除いたものと一致する。
    static func gradableAnnotations(in project: ProjectDocument) -> [Annotation] {
        project.annotations.filter { $0.status == .confirmed && ConformanceEngine.isGradable($0) }
    }

    /// `AlignmentEstimator` の既定設定での登録推定。重い同期計算（NCC 全探索）なので、
    /// UI スレッドを持つ呼び出し側（GUI）は自身で `Task.detached` に包んで呼ぶこと。
    static func estimateAlignment(baseline: CGImage, verify: CGImage) throws -> AlignmentResult {
        try AlignmentEstimator().estimate(baseline: baseline, verify: verify)
    }

    /// 手動オフセット fallback（GUI の Verify パネル）を自動推定へ適用した登録を返す。
    /// offset は手動値で置き換える。scale は自動推定が信頼できる場合だけ引き継ぐ。
    /// 信頼できない推定の scale は平坦な相関面の偶然の勝者、または異方性で棄却された値で、
    /// それで resample すると未変更の doNotChange 領域が偽 `violated` になる。その場合は
    /// 画像寸法から等方な密度比 m = verify幅 / baseline幅 が 1px 以内で高さとも整合するときだけ
    /// m を使って採点可能下限の confidence を与え、整合しなければ confidence を据え置く
    /// （全領域 `unclear`）。
    static func applyingManualOffset(
        _ manualOffset: PointValue,
        to automatic: AlignmentResult,
        baselineSize: CGSize,
        verifySize: CGSize
    ) -> AlignmentResult {
        var alignment = automatic
        alignment.offset = manualOffset
        guard !AlignmentEstimator.isConfident(automatic) else { return alignment }
        guard baselineSize.width > 0, baselineSize.height > 0,
              verifySize.width > 0, verifySize.height > 0 else { return alignment }
        let density = verifySize.width / baselineSize.width
        guard abs(density * baselineSize.height - verifySize.height) <= 1 else { return alignment }
        alignment.scale = Double(density)
        alignment.confidence = AlignmentEstimator.minimumConfidence
        return alignment
    }

    /// 非同期採点の開始後に入力や手動判定が変わっていないか。
    /// 同じドキュメント内の画像差し替え・注釈編集も、旧座標系の判定を無効にする。
    static func canApplyResult(from snapshot: ProjectDocument, to current: ProjectDocument) -> Bool {
        guard snapshot.mode == current.mode,
              let role = baselineRole(for: snapshot.mode) else { return false }
        return snapshot.images.first(where: { $0.role == role }) == current.images.first(where: { $0.role == role })
            && snapshot.verifyImageRef == current.verifyImageRef
            && snapshot.annotations == current.annotations
            && snapshot.verdicts == current.verdicts
            && snapshot.round == current.round
    }

    /// 確定済み注釈（`status == .confirmed`）だけを対象に `ConformanceEngine` で採点する
    /// （docs/spec/15「採点対象」）。GUI / CLI 共通の採点コア。
    static func grade(
        project: ProjectDocument,
        baseline: CGImage,
        verify: CGImage,
        alignment: AlignmentResult
    ) async throws -> [ConformanceVerdict] {
        let graded = project.annotations.filter { $0.status == .confirmed }
        return try await ConformanceEngine().grade(
            annotations: graded, baseline: baseline, verify: verify, alignment: alignment, mode: project.mode,
            beforeRectsShareBaselineFrame: beforeRectsShareBaselineFrame(project: project)
        )
    }

    /// beforeAfter の beforeRect フォールバックを baseline（after）へ当ててよいか（docs/spec/15「採点対象」）。
    /// before と after の画素寸法が異なると、同じ数値の矩形が after では別の要素を指す。
    /// 寸法の不一致を確認できたときだけ不可とし、比べる before 画像が無い場合は従来どおり当てる。
    static func beforeRectsShareBaselineFrame(project: ProjectDocument) -> Bool {
        guard project.mode == .beforeAfter,
              let before = project.images.first(where: { $0.role == .before }),
              let after = project.images.first(where: { $0.role == .after }) else { return true }
        return before.width == after.width && before.height == after.height
    }

    /// `estimateAlignment` + `grade` を直列実行する一括ヘルパー。GUI の `Task.detached` オフロード
    /// や手動オフセット fallback を必要としない呼び出し側（CLI 等）向け。
    static func run(
        project: ProjectDocument,
        baseline: CGImage,
        verify: CGImage
    ) async throws -> (alignment: AlignmentResult, verdicts: [ConformanceVerdict]) {
        let alignment = try estimateAlignment(baseline: baseline, verify: verify)
        let verdicts = try await grade(project: project, baseline: baseline, verify: verify, alignment: alignment)
        return (alignment, verdicts)
    }
}
