import Foundation
import CoreGraphics

/// 出力画像のバッジ衝突回避ヘルパー（docs/spec/05・spec/18、P4/C1）。
///
/// 同一/近接 `targetRect` の注釈で ID バッジが重なり片方が隠れる問題を解決する。
/// 1 回の描画パス内で `placed` 矩形を共有し、`desired` が既存矩形と交差する間だけ
/// 下方向へ `step`（≒ badge 高さ + gap）ずらして最初の空き位置を確定する。
///
/// 設計方針:
/// - 純関数（CoreGraphics のみ依存）として単体テスト可能。
/// - バッジは元アンカー近傍に留めるのが原則。最初の空き位置で停止し、移動は最小限に抑える。
/// - 無限ループ防止のため最大試行回数を設ける（到達時は最後の候補をそのまま返す）。
/// 1 描画パス内でバッジ確定矩形を共有するための参照型トラッカー。
/// `drawBadge` 系へ optional で渡し、non-nil のときだけ衝突回避を有効化する（パネル単位でリセット）。
final class BadgeCollisionTracker {
    /// 確定済みバッジ矩形（描画パスごとにインスタンスを作り直してリセットする）。
    var placed: [CGRect] = []

    init() {}
}

enum BadgeLayout {

    /// キャンバス描画（`AnnotationLayerView`）のバッジ寸法の見積もり。
    /// 描画とヒットテスト（`annotationBadgeHitRects`）が同じ矩形を計算できるよう共有する。
    static func estimatedBadgeSize(for label: String) -> CGSize {
        let estimatedTextWidth = CGFloat(label.count) * 8.5
        return CGSize(width: max(28, estimatedTextWidth + 16), height: 26)
    }

    /// ID マーカーの描画とヒットテストが共有する、対象矩形の外側の配置。
    /// 実際のパネル範囲を使い、下側・右側の clip も避ける。範囲が不明な単体利用時のみ非負領域へ退避する。
    static func canvasBadgeRect(target: CGRect, label: String, bounds: CGRect? = nil) -> CGRect {
        outsideBadgeRect(
            target: target,
            badgeSize: estimatedBadgeSize(for: label),
            gap: 4,
            bounds: bounds ?? nonNegativeBounds
        )
    }

    /// パネル範囲が不明な場合のフォールバック。実際のキャンバス描画では
    /// `CoordinateMapper.viewBounds` を使い、右端・下端も含めて配置を制約する。
    static let nonNegativeBounds = CGRect(
        x: 0, y: 0,
        width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude
    )

    /// `target` と交差しない位置に `badgeSize` のバッジ矩形を配置する。
    ///
    /// 優先順は左上外側 → 上側 → 右上外側 → 左下外側 → 下側 → 右下外側。
    /// `bounds` が渡されたときは、対象矩形と交差せず、かつ bounds 内に収まる最初の候補を選ぶ。
    /// どの候補も bounds に収まらない場合でも、対象矩形と交差しない候補を返して
    /// 「注釈が選択矩形を隠さない」ことを優先する。
    static func outsideBadgeRect(
        target: CGRect,
        badgeSize: CGSize,
        gap: CGFloat,
        bounds: CGRect? = nil
    ) -> CGRect {
        let target = target.standardized
        let width = max(0, badgeSize.width)
        let height = max(0, badgeSize.height)
        let gap = max(0, gap)
        let size = CGSize(width: width, height: height)

        let candidates = [
            CGPoint(x: target.minX - gap - width, y: target.minY - gap - height),
            CGPoint(x: target.minX, y: target.minY - gap - height),
            CGPoint(x: target.maxX + gap, y: target.minY - gap - height),
            CGPoint(x: target.minX - gap - width, y: target.maxY + gap),
            CGPoint(x: target.minX, y: target.maxY + gap),
            CGPoint(x: target.maxX + gap, y: target.maxY + gap),
            CGPoint(x: target.minX - gap - width, y: target.midY - height / 2),
            CGPoint(x: target.maxX + gap, y: target.midY - height / 2)
        ].map { CGRect(origin: $0, size: size) }

        func avoidsTarget(_ rect: CGRect) -> Bool {
            !rect.intersects(target)
        }

        if let bounds {
            if let contained = candidates.first(where: { avoidsTarget($0) && bounds.contains($0) }) {
                return contained
            }
        } else if let first = candidates.first(where: avoidsTarget) {
            return first
        }

        if let firstOutside = candidates.first(where: avoidsTarget) {
            return firstOutside
        }
        return CGRect(origin: CGPoint(x: target.minX, y: target.minY - gap - height), size: size)
    }

    /// `desired` を `placed` のいずれとも交差しない位置へ下方向にずらして確定し、`placed` に追加して返す。
    /// - Parameters:
    ///   - desired: 希望するバッジ矩形（衝突が無ければそのまま使う）。
    ///   - placed: 同一描画パスで既に確定したバッジ矩形群。確定矩形が追記される（in-out）。
    ///   - step: バッジ高さ + gap。`step - desired.height` を衝突相手との縦の間隔として使う
    ///     （同じ位置に重なったバッジはちょうど step だけ下がる）。
    /// - Returns: 衝突を解消した確定矩形。
    static func resolvedBadgeOrigin(
        desired: CGRect,
        placed: inout [CGRect],
        step: CGFloat
    ) -> CGRect {
        var candidate = desired
        // step が非正なら回避できないため、衝突判定のみ行いそのまま確定する（無限ループ防止）。
        guard step > 0 else {
            placed.append(candidate)
            return candidate
        }
        // 交差する矩形のうち最も下のものの直下へ移す。候補は下へしか動かないため、一度越えた
        // 矩形とは再び交差せず、placed 件数以内の移動で必ず空き位置に着く。固定 step で下げると
        // 1 つの矩形が 2 回続けて塞ぐことがあり、試行上限で打ち切ると重なったまま確定していた。
        let gap = max(0, step - candidate.height)
        for _ in 0...placed.count {
            guard let blocker = placed.filter({ $0.intersects(candidate) }).max(by: { $0.maxY < $1.maxY }) else {
                break
            }
            candidate.origin.y = blocker.maxY + gap
        }
        placed.append(candidate)
        return candidate
    }
}
