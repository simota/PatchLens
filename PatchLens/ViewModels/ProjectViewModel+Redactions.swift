import Foundation
import CoreGraphics

// MARK: - Redactions（ぼかしマスク, docs/spec/07）
extension ProjectViewModel {
    /// キャンバスのパネル（注釈の矩形の役割）が表すマスクの適用先。
    /// single（`.target`）は nil = 全画像（従来どおり）。before/after・variants はそのパネルの画像だけ。
    func maskImageRef(for rectRole: AnnotationRectRole) -> ImageRef? {
        switch rectRole {
        case .target:          return nil
        case .before:          return ImageRef(kind: .role, value: ImageAsset.Role.before.rawValue)
        case .after:           return ImageRef(kind: .role, value: ImageAsset.Role.after.rawValue)
        case .variant(let key): return ImageRef(kind: .variant, value: key)
        }
    }

    /// `panel` に表示するマスク（画像指定の無いマスクは全パネルに表示する）。
    func redactions(visibleOn panel: ImageRef?) -> [Redaction] {
        project.redactions.filter { $0.isVisible(onPanel: panel) }
    }

    /// マスクの適用先を利用者向けに表す（Inspector・アクセシビリティ用）。
    func maskTargetLabel(for redaction: Redaction) -> String {
        guard let ref = redaction.imageRef else {
            return project.mode == .single ? "Screenshot" : "All images"
        }
        let variantLabels = Dictionary(
            project.images.compactMap { asset in asset.variant.map { ($0.key, $0.label) } },
            uniquingKeysWith: { first, _ in first }
        )
        return ref.label(variantLabels: variantLabels)
    }

    /// Inspector の「Applies to」で選べる適用先。先頭は全画像（nil）。single では選択肢を出さない（空配列）。
    /// before/after は Before / After、variants は各版（画像の並び順）。
    func maskTargetOptions() -> [(label: String, imageRef: ImageRef?)] {
        var options: [(label: String, imageRef: ImageRef?)] = []
        switch project.mode {
        case .single:
            return options
        case .beforeAfter:
            options.append((label: "All images", imageRef: nil))
            options.append((label: "Before", imageRef: maskImageRef(for: .before)))
            options.append((label: "After", imageRef: maskImageRef(for: .after)))
        case .variants:
            options.append((label: "All images", imageRef: nil))
            for variant in project.images.compactMap({ $0.variant }) {
                let label = variant.label.isEmpty ? variant.key : variant.label
                options.append((label: label, imageRef: ImageRef(kind: .variant, value: variant.key)))
            }
        }
        return options
    }

    /// マスクの適用先を変える（別のパネルへ移す、全画像へ広げる）。矩形は同じ Image Coordinate のまま。
    /// 同じ位置に同じ情報がある before/after では、描き直さずに両方へ適用できる。
    func setRedactionImageRef(id: String, to imageRef: ImageRef?) {
        guard let index = project.redactions.firstIndex(where: { $0.id == id }),
              project.redactions[index].imageRef != imageRef else { return }
        project.redactions[index].imageRef = imageRef
    }

    /// ドラッグ開始点〜終了点のビュー矩形をマスク領域として追加する。
    /// rect は画像座標（CoordinateMapper 経由）に変換して保持する。
    /// `imageRef`: マスクを描いたパネルの画像（`maskImageRef(for:)`）。nil は全画像へ適用する。
    @discardableResult
    func addRedaction(from start: CGPoint, to end: CGPoint, mapper: CoordinateMapper, imageRef: ImageRef? = nil) -> Redaction {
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
            radius: 12,
            imageRef: imageRef
        )
        project.redactions.append(redaction)
        selectedRedactionID = redaction.id
        return redaction
    }

    /// ビュー座標のタップ位置にあるマスク（最前面優先）の ID を返す。なければ nil。
    /// rect は画像座標で保持しているため、タップ点を画像座標へ変換して contains 判定する。
    /// `panel`: タップしたパネルの画像。そのパネルに表示されているマスクだけを当てる（nil は全マスク）。
    func redactionID(atViewPoint point: CGPoint, mapper: CoordinateMapper, panel: ImageRef? = nil) -> String? {
        let imagePointRect = mapper.viewToImage(CGRect(origin: point, size: .zero))
        let imagePoint = CGPoint(x: imagePointRect.x, y: imagePointRect.y)
        return redactions(visibleOn: panel).reversed().first { redaction in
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
