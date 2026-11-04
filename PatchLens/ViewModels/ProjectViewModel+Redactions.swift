import Foundation
import CoreGraphics

// MARK: - Redactions（ぼかしマスク, docs/spec/07）
extension ProjectViewModel {
    /// ドラッグ開始点〜終了点のビュー矩形をマスク領域として追加する。
    /// rect は画像座標（CoordinateMapper 経由）に変換して保持する。
    @discardableResult
    func addRedaction(from start: CGPoint, to end: CGPoint, mapper: CoordinateMapper) -> Redaction {
        let viewRect = CGRect(
            x: min(start.x, end.x),
            y: min(start.y, end.y),
            width: abs(end.x - start.x),
            height: abs(end.y - start.y)
        )
        let redaction = Redaction(
            id: nextRedactionID(),
            rect: mapper.viewToImage(viewRect),
            style: .blur,
            radius: 12
        )
        project.redactions.append(redaction)
        selectedRedactionID = redaction.id
        return redaction
    }

    /// ビュー座標のタップ位置にあるマスク（最前面優先）の ID を返す。なければ nil。
    /// rect は画像座標で保持しているため、タップ点を画像座標へ変換して contains 判定する。
    func redactionID(atViewPoint point: CGPoint, mapper: CoordinateMapper) -> String? {
        let imagePointRect = mapper.viewToImage(CGRect(origin: point, size: .zero))
        let imagePoint = CGPoint(x: imagePointRect.x, y: imagePointRect.y)
        return project.redactions.reversed().first { redaction in
            if CGRect(
                x: redaction.rect.x,
                y: redaction.rect.y,
                width: redaction.rect.width,
                height: redaction.rect.height
            ).contains(imagePoint) {
                return true
            }
            // 描画と同じ外側配置を使い、見えている ID をそのまま掴めるようにする。
            let badgeRect = BadgeLayout.canvasBadgeRect(
                target: mapper.imageToView(redaction.rect),
                label: redaction.id,
                bounds: mapper.viewBounds
            ).insetBy(dx: -4, dy: -4)
            return badgeRect.contains(point)
        }?.id
    }

    /// 掴んだマスクを、ドラッグ開始時の rect `original` からの総変位 `viewTranslation`（ビュー座標）で
    /// 平行移動する。イベントごとの差分を積み上げず、呼び出し側はタップとみなす揺れでは `.zero` を渡す
    /// （`moveGrabbedAnnotation` と同じ規約）。選択のためのクリックでマスクがずれると、覆っていた
    /// 個人情報の端が書き出し画像に露出しうる。
    func moveGrabbedRedaction(id: String, from original: RectValue, viewTranslation: CGSize, mapper: CoordinateMapper) {
        guard let index = project.redactions.firstIndex(where: { $0.id == id }) else { return }
        let delta = mapper.scaleDragDelta(viewTranslation)
        var moved = original
        moved.x += delta.width
        moved.y += delta.height
        // 位置が変わらないなら書き換えない（タップだけで未保存状態や Undo ステップを作らない）。
        guard project.redactions[index].rect != moved else { return }
        project.redactions[index].rect = moved
    }

    func updateRedaction(id: String, radius: Double) {
        guard let index = project.redactions.firstIndex(where: { $0.id == id }) else { return }
        project.redactions[index].radius = radius
    }

    func removeRedaction(id: String) {
        project.redactions.removeAll { $0.id == id }
        if selectedRedactionID == id {
            selectedRedactionID = nil
        }
    }
}
