import Foundation
import CoreGraphics

// MARK: - Text-layout measurement (docs/spec/09 §LLM Readability Diagnostics: Small Text / Overlapping Callouts)
//
// どちらも `render()` の描画式をそのまま再利用しつつ、CGContext 生成も画像デコードも行わない
// 計測専用ヘルパー。既存の `calloutOverflowCount`（SheetRenderer+HumanReadable.swift）と同じ方針。
extension SheetRenderer {

    /// ID バッジ（18*s, drawBadge）と instruction 本文（17*s, drawInstructions）のうち、
    /// 実際に PNG へ焼き込まれる最小の文字サイズ（device px）を返す。config のみに依存し、
    /// 注釈内容や画像には依存しない（フォントサイズはどの注釈でも同じ式で決まるため）。
    static func smallestRenderedTextPx(config: ExportConfig) -> CGFloat {
        guard config.outputWidth > 0 else { return 0 }
        let width = CGFloat(min(config.outputWidth, Self.maximumOutputDimension))
        let s = width / 1200.0
        let device = SheetRenderer().outputDeviceScale(requested: config.outputScale, width: width, height: width)
        let badgeFontPt = 18 * s   // SheetRenderer+Annotations.swift drawBadge
        let bodyFontPt = 17 * s    // SheetRenderer+Instructions.swift drawInstructions
        return min(badgeFontPt, bodyFontPt) * device
    }

    /// パネル（single の screenshotCard / beforeAfter の before・after / variants の各パネル）ごとに
    /// `BadgeCollisionTracker` + `BadgeLayout.resolvedBadgeOrigin` を走らせ、希望位置から実際に
    /// 避退（displace）させられた ID バッジの総数を返す。`drawBadge` と同じ「外側優先→bounds クランプ」
    /// の希望位置計算・サイズ計算式をミラーするが、CGContext への描画は一切行わない。
    ///
    /// アンカーは各注釈の rect 系フィールド（targetRect/beforeRect/afterRect/variantRects、
    /// move は destinationRect も追加）の原点のみを対象とする。arrow shape は callout の矢印始点に
    /// バッジを置くため対象外（衝突は稀であり、rect 系だけでも大半のケースを検出できる近似）。
    /// 画像は project の ImageAsset メタデータ（width/height）だけを使い、デコードは行わない。
    static func badgeCollisionCount(project: ProjectDocument, config: ExportConfig) -> Int {
        guard config.outputWidth > 0 else { return 0 }
        let width = CGFloat(min(config.outputWidth, Self.maximumOutputDimension))
        let s = width / 1200.0
        let margin: CGFloat = 32 * s
        let gutter: CGFloat = 24 * s
        let bodyWidth = width - margin * 2
        let screenshotColWidth = (bodyWidth - gutter) * 0.56
        guard screenshotColWidth > 0 else { return 0 }

        let confirmed = project.annotations.filter { $0.status == .confirmed }
        guard !confirmed.isEmpty else { return 0 }
        let labels = project.annotationDisplayLabels
        let measurer = SheetRenderer()

        func label(_ annotation: Annotation) -> String { labels[annotation.id] ?? annotation.id }

        func badgeSize(for text: String) -> CGSize {
            let font = measurer.monoFont(ofSize: 18 * s, weight: .bold)
            let textSize = measurer.measure(text, font: font)
            return CGSize(width: max(38 * s, textSize.width + 18 * s),
                          height: max(30 * s, textSize.height + 12 * s))
        }

        // drawBadge（SheetRenderer+Annotations.swift）の希望位置計算をパネルローカル座標でミラーする。
        func desiredOrigin(anchor: CGPoint, size: CGSize, bounds: CGRect?) -> CGPoint {
            let minX = bounds?.minX ?? 0
            let minY = bounds?.minY ?? 0
            var origin = CGPoint(x: anchor.x - 4 * s - size.width, y: anchor.y - 4 * s - size.height)
            if origin.x < minX || origin.y < minY {
                origin = CGPoint(x: anchor.x + 4 * s, y: anchor.y - 4 * s - size.height)
                if origin.y < minY { origin.y = anchor.y + 4 * s }
            }
            if let bounds {
                origin.x = min(max(origin.x, bounds.minX), bounds.maxX - size.width)
            }
            return origin
        }

        // 1 パネル分の衝突数（希望位置から動かされたバッジの数）を数える。
        func collisionCount(anchors: [(label: String, point: CGPoint)], scale: CGFloat, bounds: CGRect?) -> Int {
            guard scale > 0 else { return 0 }
            var placed: [CGRect] = []
            var count = 0
            for (text, point) in anchors {
                let anchor = CGPoint(x: point.x * scale, y: point.y * scale)
                let size = badgeSize(for: text)
                let desired = CGRect(origin: desiredOrigin(anchor: anchor, size: size, bounds: bounds), size: size)
                let resolved = BadgeLayout.resolvedBadgeOrigin(desired: desired, placed: &placed, step: size.height + 4 * s)
                if resolved.origin != desired.origin { count += 1 }
            }
            return count
        }

        var total = 0
        switch project.mode {
        case .beforeAfter:
            let baPanelGutter: CGFloat = 16 * s
            let baPanelWidth = (screenshotColWidth - baPanelGutter) / 2
            let sides: [(role: ImageAsset.Role, rectOf: (Annotation) -> RectValue?)] = [
                (.before, { $0.beforeRect }),
                (.after, { $0.afterRect })
            ]
            for side in sides {
                guard let asset = project.images.first(where: { $0.role == side.role }), asset.width > 0 else { continue }
                let scale = baPanelWidth / CGFloat(asset.width)
                let anchors = confirmed.compactMap { annotation -> (String, CGPoint)? in
                    guard let r = side.rectOf(annotation) else { return nil }
                    return (label(annotation), CGPoint(x: r.x, y: r.y))
                }
                let bounds = CGRect(x: 0, y: 0, width: baPanelWidth, height: .greatestFiniteMagnitude)
                total += collisionCount(anchors: anchors, scale: scale, bounds: bounds)
            }
        case .variants:
            let variantAssets = project.images.filter { $0.variant != nil }
            guard !variantAssets.isEmpty else { return 0 }
            let variantPanelGutter: CGFloat = 16 * s
            let totalGutters = variantPanelGutter * CGFloat(variantAssets.count - 1)
            let singlePanelW = (screenshotColWidth - totalGutters) / CGFloat(variantAssets.count)
            for asset in variantAssets {
                guard asset.width > 0, let key = asset.variant?.key else { continue }
                let scale = singlePanelW / CGFloat(asset.width)
                let anchors = confirmed.compactMap { annotation -> (String, CGPoint)? in
                    guard let vr = annotation.variantRects?.first(where: { $0.variantKey == key }) else { return nil }
                    return (label(annotation), CGPoint(x: vr.rect.x, y: vr.rect.y))
                }
                let bounds = CGRect(x: 0, y: 0, width: singlePanelW, height: .greatestFiniteMagnitude)
                total += collisionCount(anchors: anchors, scale: scale, bounds: bounds)
            }
        case .single:
            guard let asset = project.images.first(where: { $0.role == .source }) ?? project.images.first,
                  asset.width > 0 else { return 0 }
            let scale = screenshotColWidth / CGFloat(asset.width)
            var anchors: [(String, CGPoint)] = []
            for annotation in confirmed {
                guard let r = annotation.targetRect ?? annotation.afterRect ?? annotation.beforeRect else { continue }
                anchors.append((label(annotation), CGPoint(x: r.x, y: r.y)))
                if annotation.type == .move, let dest = annotation.destinationRect {
                    anchors.append((label(annotation), CGPoint(x: dest.x, y: dest.y)))
                }
            }
            // drawScreenshotCard は drawBadge に bounds を渡さない（single は 1 パネルのみでカードを
            // はみ出しても隣パネルに干渉しないため）。
            total += collisionCount(anchors: anchors, scale: scale, bounds: nil)
        }
        return total
    }
}
