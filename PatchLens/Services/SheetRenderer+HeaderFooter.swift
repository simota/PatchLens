import Foundation
import CoreGraphics
import AppKit

// MARK: - Header / Footer (slate-900 chrome strips for visual rhythm)
extension SheetRenderer {
    /// 上部 dark 帯: Title + Goal のみ（Mode/Version/Date/Prepared by 等のメタは LLM ノイズなので非搭載）。
    func drawHeader(_ context: CGContext, project: ProjectDocument, rect: CGRect, s: CGFloat) {
        fill(context, rect: rect, hex: 0x0F172A)

        // タイトル（Screen Name があれば "Screen: <name>  —  <title>" の形式）。
        // ヘッダ帯は 72*s の固定高なので、長文タイトルは折り返さず 1 行 + … で切り詰める
        // （折り返すと Goal 行に重なり帯からあふれる）。
        let title = project.title.isEmpty ? "UI Change Request" : project.title
        let displayTitle: String
        if project.screenName.isEmpty {
            displayTitle = title
        } else {
            displayTitle = "Screen: \(project.screenName)  —  \(title)"
        }
        let textWidth = rect.width - 64 * s
        let titleFont = NSFont.systemFont(ofSize: 24 * s, weight: .bold)
        let titleLine = displayTitle.replacingOccurrences(of: "\n", with: " ")
        drawText(truncateToMaxLines(titleLine, font: titleFont, maxWidth: textWidth, maxLines: 1),
                 at: CGPoint(x: 32 * s, y: 14 * s),
                 font: titleFont, hex: 0xF8FAFC,
                 maxWidth: textWidth)

        // Goal: 空でなければサブタイトルとして 1 行（改行は空白に正規化し、折り返さず … で切り詰める）。
        if !project.goal.isEmpty {
            let goalFont = NSFont.systemFont(ofSize: 14 * s, weight: .regular)
            let goalLine = project.goal.replacingOccurrences(of: "\n", with: " ")
            drawText(truncateToMaxLines(goalLine, font: goalFont, maxWidth: textWidth, maxLines: 1),
                     at: CGPoint(x: 32 * s, y: 44 * s),
                     font: goalFont, hex: 0x94A3B8,
                     maxWidth: textWidth)
        }
    }

    /// 下部 dark 帯: 情報を載せない視覚的閉じのみ（body との「メリハリ」目的）。
    func drawFooter(_ context: CGContext, rect: CGRect) {
        fill(context, rect: rect, hex: 0x0F172A)
    }

    // MARK: - Design Direction band (docs/spec/14)

    /// バンドに描く各行テキストを組み立てる。draw と height で同じソースを使い、レイアウトを一致させる。
    /// excludes は内部 ID のまま描くと、注釈削除後に別注釈の表示ラベルと一致してしまうため、
    /// instructions.md / annotations.json と同じ表示ラベルへ変換する。
    func directiveBandLines(_ d: ProjectDirective, project: ProjectDocument) -> (header: String, body: [String], caution: String?) {
        let preset = d.referenceStyle?.named
        let header: String
        if let preset {
            header = "Design Direction — \(d.type.rawValue.capitalized): \(preset.displayName)"
        } else {
            header = "Design Direction — \(d.type.rawValue.capitalized)"
        }
        var body: [String] = []
        if let preset { body.append(preset.character) }
        if let preset, !preset.tokenSignature.isEmpty {
            body.append("Tokens: " + preset.tokenSignature.map { "\($0.token)=\($0.value)" }.joined(separator: "; "))
        }
        if !d.tokenIntents.isEmpty {
            body.append("Intents: " + d.tokenIntents.map { t -> String in
                var str = "\(t.token) \(t.direction)"
                if let target = t.target { str += "→\(target)" }
                return str
            }.joined(separator: "  ·  "))
        }
        if !d.excludes.isEmpty {
            body.append("Excludes: " + d.excludes.map { project.annotationDisplayLabel(for: $0) }.joined(separator: ", "))
        }
        return (header, body, preset?.accessibilityCaution)
    }

    func directiveBandHeight(_ d: ProjectDirective, project: ProjectDocument, width: CGFloat, s: CGFloat) -> CGFloat {
        let parts = directiveBandLines(d, project: project)
        let padV: CGFloat = 14 * s
        let titleH: CGFloat = 24 * s
        let bodyFont = NSFont.systemFont(ofSize: 13.5 * s)
        let lineH: CGFloat = 18 * s
        let textWidth = width - 64 * s
        var h = padV + titleH
        for text in parts.body { h += CGFloat(max(1, wrappedLineCount(text, font: bodyFont, maxWidth: textWidth))) * lineH }
        if let caution = parts.caution {
            h += CGFloat(max(1, wrappedLineCount(caution, font: bodyFont, maxWidth: textWidth))) * lineH
        }
        return h + padV
    }

    /// ヘッダ直下の Design Direction バンド。淡い indigo 地 + 左アクセントバー。
    func drawDirectiveBand(_ context: CGContext, directive d: ProjectDirective, project: ProjectDocument, rect: CGRect, s: CGFloat) {
        fill(context, rect: rect, hex: 0xEEF2FF)
        fill(context, rect: CGRect(x: rect.minX, y: rect.minY, width: 6 * s, height: rect.height), hex: 0x6366F1)

        let parts = directiveBandLines(d, project: project)
        let x = rect.minX + 32 * s
        let textWidth = rect.width - 64 * s
        var y = rect.minY + 14 * s

        drawText(parts.header, at: CGPoint(x: x, y: y),
                 font: .systemFont(ofSize: 15 * s, weight: .semibold), hex: 0x312E81, maxWidth: textWidth)
        y += 24 * s

        let bodyFont = NSFont.systemFont(ofSize: 13.5 * s)
        let lineH: CGFloat = 18 * s
        for text in parts.body {
            drawText(text, at: CGPoint(x: x, y: y), font: bodyFont, hex: 0x4338CA, maxWidth: textWidth)
            y += CGFloat(max(1, wrappedLineCount(text, font: bodyFont, maxWidth: textWidth))) * lineH
        }
        if let caution = parts.caution {
            drawText("\u{26A0} \(caution)", at: CGPoint(x: x, y: y),
                     font: bodyFont, hex: 0xB45309, maxWidth: textWidth)
        }
    }
}
