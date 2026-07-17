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
            // ID バッジは rect 左上角を中心に描かれ、約半分がマスク外へはみ出す
            // （RedactionLayerView.maskBadge）。見えているバッジを掴んで選択・移動
            // できるよう、バッジ矩形（ビュー座標・ズーム非依存の固定サイズ）にも
            // 当たり判定を持たせる（annotationBadgeHitRects と同方針）。
            let corner = mapper.imageToView(redaction.rect).origin
            let badgeSize = BadgeLayout.estimatedBadgeSize(for: redaction.id)
            let badgeRect = CGRect(
                x: corner.x - badgeSize.width / 2,
                y: corner.y - badgeSize.height / 2,
                width: badgeSize.width,
                height: badgeSize.height
            ).insetBy(dx: -4, dy: -4)
            return badgeRect.contains(point)
        }?.id
    }

    /// 掴んだマスクをドラッグ移動する。ビュー座標の変位を画像座標へ変換して rect を平行移動する
    /// （`moveAnnotation` と同じ規約）。
    func moveRedaction(id: String, viewTranslation: CGSize, mapper: CoordinateMapper) {
        guard let index = project.redactions.firstIndex(where: { $0.id == id }) else { return }
        let delta = mapper.scaleDragDelta(viewTranslation)
        project.redactions[index].rect.x += delta.width
        project.redactions[index].rect.y += delta.height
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
