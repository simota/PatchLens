import Foundation
import CoreGraphics

/// 差分候補（`DiffGroup`）の手動統合・分割（docs/spec/08「UI 上の差分候補操作」/ FR-007）。
///
/// DiffEngine は候補を提示するだけで、粒度の最終判断はユーザーが行う。ここは画素を読まない
/// 純粋な集合操作に限定し、分割時の再検出（画素依存）は ViewModel が DiffEngine で行ってから
/// `replace(_:with:in:)` へ部分候補を渡す。
///
/// 規則:
/// - 対象は `status == .candidate` の候補だけ。採用済み（注釈へ昇格済み）や無視済みの候補を
///   巻き込むと、昇格済み注釈との対応（矩形一致による削除時の復帰）が壊れるため拒否する。
/// - 新しい候補 ID は既存の最大番号 + 1 で採番し、表示中の他候補の ID を振り直さない。
///   ユーザーが「D3」を見ながら操作している最中に別候補の番号が変わると取り違えるため。
/// - 統合・分割の結果は元の候補があった位置へ挿入し、一覧の並びを保つ。
enum DiffGroupEditor {
    /// 次の候補 ID（"D" + 既存最大番号 + 1）。数値でない既存 ID は無視する。
    /// 最大番号が Int.max の外部データでは、存在しない最小の正整数へ退避する。
    static func nextGroupID(existing groups: [DiffGroup], reserved: Set<String> = []) -> String {
        let numbers = Set((groups.map(\.id) + reserved).compactMap { id -> Int? in
            guard id.first == "D", let number = Int(id.dropFirst()), number > 0 else { return nil }
            return number
        })
        let maximum = numbers.max() ?? 0
        if maximum < Int.max { return "D\(maximum + 1)" }
        var candidate = 1
        while numbers.contains(candidate) { candidate += 1 }
        return "D\(candidate)"
    }

    /// 2 件以上の候補を 1 件へ統合した結果。統合できない場合は nil（入力を変更しない）。
    ///
    /// - 矩形: before / after それぞれの外接矩形（片側が全件 nil ならその側は nil）。
    /// - diffPixels: 合計（オーバーフローは Int.max で飽和）。
    /// - confidence: DiffEngine と同じ「変更画素数 / 外接矩形面積」の密度を 0...1 に収めたもの。
    ///   各候補の confidence 平均ではなく、統合後の領域で再計算する（隙間の多い統合は低く出る）。
    /// - classification: 全件が同じならそれを保ち、異なれば DiffEngine の既定値 "changed"。
    static func merge(
        _ ids: [DiffGroup.ID],
        in groups: [DiffGroup]
    ) -> (groups: [DiffGroup], merged: DiffGroup)? {
        let idSet = Set(ids)
        let targets = groups.filter { idSet.contains($0.id) && $0.status == .candidate }
        // 指定 ID のうち 1 件でも存在しない・候補でないものがあれば、意図と異なる統合を避けて拒否する。
        guard targets.count >= 2, targets.count == idSet.count,
              let firstIndex = groups.firstIndex(where: { idSet.contains($0.id) }) else {
            return nil
        }

        let beforeRect = unionRect(targets.compactMap(\.beforeRect))
        let afterRect = unionRect(targets.compactMap(\.afterRect))
        guard beforeRect != nil || afterRect != nil else { return nil }

        let diffPixels = targets.reduce(0) { total, group in
            let (sum, overflow) = total.addingReportingOverflow(max(0, group.diffPixels))
            return overflow ? Int.max : sum
        }
        let classifications = Set(targets.map(\.classification))
        let classification = classifications.count == 1 ? targets[0].classification : "changed"
        let densityRect = afterRect ?? beforeRect
        let merged = DiffGroup(
            id: nextGroupID(existing: groups),
            status: .candidate,
            beforeRect: beforeRect,
            afterRect: afterRect,
            diffPixels: diffPixels,
            classification: classification,
            confidence: density(pixels: diffPixels, in: densityRect)
        )

        var result = groups.filter { !idSet.contains($0.id) }
        // 元の先頭候補の位置（除去後の座標）へ挿入する。
        let insertIndex = groups[..<firstIndex].filter { !idSet.contains($0.id) }.count
        result.insert(merged, at: insertIndex)
        return (result, merged)
    }

    /// 1 件の候補を、再検出で得た部分候補へ置き換える（分割）。
    ///
    /// `parts` は候補領域を切り出した画像で検出した結果で、座標は切り出し領域の左上原点。
    /// `origin` だけ平行移動し、親候補の矩形からはみ出す部分はクランプする。
    /// 部分候補が 2 件未満なら分割にならないため nil を返し、入力を変更しない。
    static func replace(
        _ id: DiffGroup.ID,
        with parts: [DiffGroup],
        origin: (x: CGFloat, y: CGFloat),
        in groups: [DiffGroup]
    ) -> (groups: [DiffGroup], parts: [DiffGroup])? {
        guard let index = groups.firstIndex(where: { $0.id == id }),
              groups[index].status == .candidate else { return nil }
        let parent = groups[index]

        var reserved: Set<String> = []
        var placed: [DiffGroup] = []
        for part in parts {
            func place(_ rect: RectValue?, within bounds: RectValue?) -> RectValue? {
                guard let rect else { return nil }
                let moved = RectValue(x: rect.x + origin.x, y: rect.y + origin.y,
                                      width: rect.width, height: rect.height)
                guard let bounds else { return moved }
                return clamp(moved, to: bounds)
            }
            let before = parent.beforeRect == nil ? nil : place(part.beforeRect ?? part.afterRect, within: parent.beforeRect)
            let after = parent.afterRect == nil ? nil : place(part.afterRect ?? part.beforeRect, within: parent.afterRect)
            guard before != nil || after != nil else { continue }
            if let before, before.width <= 0 || before.height <= 0 { continue }
            if let after, after.width <= 0 || after.height <= 0 { continue }
            let newID = nextGroupID(existing: groups, reserved: reserved)
            reserved.insert(newID)
            placed.append(DiffGroup(
                id: newID,
                status: .candidate,
                beforeRect: before,
                afterRect: after,
                diffPixels: max(0, part.diffPixels),
                classification: parent.classification,
                confidence: min(1, max(0, part.confidence.isFinite ? part.confidence : 0))
            ))
        }
        guard placed.count >= 2 else { return nil }

        var result = groups
        result.replaceSubrange(index...index, with: placed)
        return (result, placed)
    }

    /// 画像の範囲に収めた整数ピクセルの切り出し矩形。範囲外・空なら nil。
    static func cropRect(for rect: RectValue, imageWidth: Int, imageHeight: Int) -> CGRect? {
        guard rect.x.isFinite, rect.y.isFinite, rect.width.isFinite, rect.height.isFinite,
              imageWidth > 0, imageHeight > 0 else { return nil }
        let minX = max(0, Int(rect.x.rounded(.down)))
        let minY = max(0, Int(rect.y.rounded(.down)))
        let maxX = min(imageWidth, Int((rect.x + rect.width).rounded(.up)))
        let maxY = min(imageHeight, Int((rect.y + rect.height).rounded(.up)))
        guard maxX > minX, maxY > minY else { return nil }
        return CGRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY)
    }

    /// 分割の再検出で試すセル幅（現在値の半分から 2px まで、半分ずつ）。
    /// 粗い順に試し、2 件以上に分かれた最初の粒度を採用する（必要以上に細かく刻まない）。
    static func splitCellSizes(from cellSize: Double) -> [Double] {
        guard cellSize.isFinite else { return [] }
        var sizes: [Double] = []
        var size = (max(2, cellSize) / 2).rounded(.down)
        while size >= 2 {
            if sizes.last != size { sizes.append(size) }
            size = (size / 2).rounded(.down)
        }
        if sizes.isEmpty { sizes = [2] }
        return sizes
    }

    // MARK: - Private

    private static func unionRect(_ rects: [RectValue]) -> RectValue? {
        guard let first = rects.first else { return nil }
        var minX = first.x, minY = first.y
        var maxX = first.x + first.width, maxY = first.y + first.height
        for rect in rects.dropFirst() {
            minX = min(minX, rect.x)
            minY = min(minY, rect.y)
            maxX = max(maxX, rect.x + rect.width)
            maxY = max(maxY, rect.y + rect.height)
        }
        return RectValue(x: minX, y: minY, width: maxX - minX, height: maxY - minY)
    }

    private static func clamp(_ rect: RectValue, to bounds: RectValue) -> RectValue {
        let minX = max(rect.x, bounds.x)
        let minY = max(rect.y, bounds.y)
        let maxX = min(rect.x + rect.width, bounds.x + bounds.width)
        let maxY = min(rect.y + rect.height, bounds.y + bounds.height)
        return RectValue(x: minX, y: minY, width: max(0, maxX - minX), height: max(0, maxY - minY))
    }

    private static func density(pixels: Int, in rect: RectValue?) -> Double {
        guard let rect else { return 0 }
        let area = Double(rect.width) * Double(rect.height)
        guard area.isFinite, area > 0 else { return 0 }
        let value = Double(pixels) / area
        return value.isFinite ? min(1, max(0, value)) : 0
    }
}
