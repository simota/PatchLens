import Foundation
import CoreGraphics

/// Changes の並び替え操作。並び順は表示ラベル `A1..An` と出力の読み順を決める
/// （`ProjectDocument+DisplayLabels`）。
enum AnnotationOrderMove: CaseIterable {
    case up
    case down
    case top
    case bottom

    var title: String {
        switch self {
        case .up: return "Move Earlier"
        case .down: return "Move Later"
        case .top: return "Move to First"
        case .bottom: return "Move to Last"
        }
    }

    var systemImage: String {
        switch self {
        case .up: return "arrow.up"
        case .down: return "arrow.down"
        case .top: return "arrow.up.to.line"
        case .bottom: return "arrow.down.to.line"
        }
    }
}

/// 複数注釈への操作（複製・並び替え）の純粋ロジック。ViewModel はこの結果を適用し、
/// Undo・選択・採番だけを担う。保存形式は変更しない（既存フィールドだけを使う）。
enum AnnotationBatchEditor {
    /// 複製を元の位置からずらす量（画像座標、実ピクセル）。重なった複製と元を見分けられる最小限の距離。
    static let duplicateStep: CGFloat = 16

    // MARK: - Reorder

    /// 動かす要素の印（`isMoving[i]`）から、新しい並び順を元のインデックス列で返す。
    /// 選択どうしの相対順は保ち、先頭（末尾）に詰まっている選択は動かない。変化がなければ nil。
    /// ID ではなく位置で扱うため、壊れたファイル由来の重複 ID があっても要素を失わない。
    static func reorderedIndices(isMoving: [Bool], _ move: AnnotationOrderMove) -> [Int]? {
        guard isMoving.contains(true) else { return nil }
        let indices = Array(isMoving.indices)
        var result = indices
        switch move {
        case .top:
            result = indices.filter { isMoving[$0] } + indices.filter { !isMoving[$0] }
        case .bottom:
            result = indices.filter { !isMoving[$0] } + indices.filter { isMoving[$0] }
        case .up:
            // 前から順に「選択の直前が非選択」なら入れ替える。連続した選択は 1 ブロックとして 1 つ上がる。
            for position in result.indices.dropFirst()
            where isMoving[result[position]] && !isMoving[result[position - 1]] {
                result.swapAt(position, position - 1)
            }
        case .down:
            for position in stride(from: result.count - 2, through: 0, by: -1)
            where isMoving[result[position]] && !isMoving[result[position + 1]] {
                result.swapAt(position, position + 1)
            }
        }
        return result == indices ? nil : result
    }

    /// ID 列に対する並び替え（テスト・表示用の便宜関数）。
    static func reorderedIDs(_ ids: [String], moving selected: Set<String>, _ move: AnnotationOrderMove) -> [String]? {
        reorderedIndices(isMoving: ids.map { selected.contains($0) }, move).map { $0.map { ids[$0] } }
    }

    // MARK: - Duplicate

    /// 複製のずらし量。右下へずらし、画像からはみ出す軸だけ逆方向へ、どちらにも収まらなければ 0 にする。
    /// 画像寸法が不明（nil・0 以下）のときは右下へずらす。
    static func duplicateDelta(for rect: RectValue?, imageSize: CGSize?, step: CGFloat = duplicateStep) -> CGSize {
        guard let rect else { return CGSize(width: step, height: step) }
        func axis(origin: CGFloat, length: CGFloat, limit: CGFloat?) -> CGFloat {
            guard let limit, limit > 0 else { return step }
            if origin + length + step <= limit { return step }
            if origin - step >= 0 { return -step }
            return 0
        }
        return CGSize(
            width: axis(origin: rect.x, length: rect.width, limit: imageSize.map(\.width)),
            height: axis(origin: rect.y, length: rect.height, limit: imageSize.map(\.height))
        )
    }

    /// `source` の複製を `newID` で作る。
    ///
    /// - 指示・種類・優先度・変更禁止とその理由・数値・振る舞い・版別指示はそのまま引き継ぐ。
    /// - 幾何（矩形・吹き出し・軌跡・移動先）は座標系ごとにずらす。移動の変位（moveDelta）は相対値なので不変。
    /// - 状態は「要確認（candidate）」にする。元と同じ指示がずれた位置のまま書き出されないよう、
    ///   Export の readiness gate で位置と文言の確認を求める。除外理由は引き継がない。
    /// - Relation / Zoom / verdict など ID 参照の従属データは複製しない（別の対象への誤った主張になるため）。
    static func duplicate(
        _ source: Annotation,
        newID: String,
        imageSize: (AnnotationRectRole) -> CGSize?,
        step: CGFloat = duplicateStep
    ) -> Annotation {
        var copy = source
        copy.id = newID
        copy.status = .candidate
        copy.exclusionReason = nil

        // target 座標系: targetRect・callout・freehand 軌跡・移動先は同じ画像上にあるため同じ量だけ動かす。
        let targetDelta = duplicateDelta(for: source.targetRect ?? source.destinationRect, imageSize: imageSize(.target), step: step)
        copy.targetRect = source.targetRect.map { offset($0, by: targetDelta) }
        copy.destinationRect = source.destinationRect.map { offset($0, by: targetDelta) }
        copy.pathPoints = source.pathPoints?.map { offset($0, by: targetDelta) }
        // 注釈共通の callout は target 座標系だけで描画される（AnnotationLayerView）。
        copy.callout = source.callout.map { offset($0, by: targetDelta) }

        if let beforeRect = source.beforeRect {
            copy.beforeRect = offset(beforeRect, by: duplicateDelta(for: beforeRect, imageSize: imageSize(.before), step: step))
        }
        if let afterRect = source.afterRect {
            copy.afterRect = offset(afterRect, by: duplicateDelta(for: afterRect, imageSize: imageSize(.after), step: step))
        }
        copy.variantRects = source.variantRects?.map { variantRect in
            let delta = duplicateDelta(for: variantRect.rect, imageSize: imageSize(.variant(key: variantRect.variantKey)), step: step)
            var moved = variantRect
            moved.rect = offset(variantRect.rect, by: delta)
            moved.callout = variantRect.callout.map { offset($0, by: delta) }
            return moved
        }
        return copy
    }

    /// 複製した幾何がすべて保存できる値か（極端な座標の注釈を複製して保存不能にしない）。
    static func isPersistable(_ annotation: Annotation) -> Bool {
        let rects = [annotation.targetRect, annotation.beforeRect, annotation.afterRect, annotation.destinationRect]
            .compactMap { $0 } + (annotation.variantRects ?? []).map(\.rect)
        let callouts = [annotation.callout].compactMap { $0 } + (annotation.variantRects ?? []).compactMap(\.callout)
        let points = (annotation.pathPoints ?? [])
            + callouts.flatMap { [$0.labelPosition, $0.arrowStart, $0.arrowEnd] }
        return rects.allSatisfy(\.isPersistable) && points.allSatisfy(\.isPersistable)
    }

    static func offset(_ rect: RectValue, by delta: CGSize) -> RectValue {
        RectValue(x: rect.x + delta.width, y: rect.y + delta.height, width: rect.width, height: rect.height)
    }

    static func offset(_ point: PointValue, by delta: CGSize) -> PointValue {
        PointValue(x: point.x + delta.width, y: point.y + delta.height)
    }

    static func offset(_ callout: Callout, by delta: CGSize) -> Callout {
        Callout(
            labelPosition: offset(callout.labelPosition, by: delta),
            arrowStart: offset(callout.arrowStart, by: delta),
            arrowEnd: offset(callout.arrowEnd, by: delta)
        )
    }
}
