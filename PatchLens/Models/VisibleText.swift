import Foundation

/// 注釈の `visibleText`（領域内に表示されている文字列）の正規化と、画像から読み取った行の整列。
///
/// 目的は「エージェントがソースコードを検索して対象の要素を見つける手がかり」を渡すこと。
/// そのため文字列は読み取った・入力したとおりに保ち（言い換え・翻訳・大文字小文字の変更をしない）、
/// 検索の邪魔になる前後の空白・空行・制御文字だけを取り除く。
enum VisibleText {
    /// 1 注釈あたりの最大行数。領域が広すぎて画面全体を読んだような場合に、出力を膨らませない。
    static let maxLines = 20
    /// 1 行あたりの最大長（Unicode コードポイント数。schema の maxLength と同じ数え方）。
    static let maxLineLength = 200

    /// 保存・出力用に正規化する。行内の改行・タブなどの制御文字は空白 1 つにし、前後の空白を除く。
    /// 空行・完全に重複する行を除き、上限を超える分は切り捨てる。何も残らなければ nil。
    static func normalized(_ lines: [String]?) -> [String]? {
        guard let lines else { return nil }
        var result: [String] = []
        var seen = Set<String>()
        for raw in lines {
            let line = normalizedLine(raw)
            guard !line.isEmpty, seen.insert(line).inserted else { continue }
            result.append(line)
            if result.count == maxLines { break }
        }
        return result.isEmpty ? nil : result
    }

    /// Inspector の複数行入力（1 行 = 1 要素）から変換する。
    static func lines(fromEditorText text: String) -> [String]? {
        normalized(text.components(separatedBy: .newlines))
    }

    /// Inspector の複数行入力へ表示する文字列。
    static func editorText(_ lines: [String]?) -> String {
        (lines ?? []).joined(separator: "\n")
    }

    private static func normalizedLine(_ raw: String) -> String {
        var scalars = String.UnicodeScalarView()
        var lastWasSpace = false
        for scalar in raw.unicodeScalars {
            let isSpace = CharacterSet.whitespacesAndNewlines.contains(scalar)
                || CharacterSet.controlCharacters.contains(scalar)
            if isSpace {
                if !lastWasSpace { scalars.append(" ") }
                lastWasSpace = true
            } else {
                scalars.append(scalar)
                lastWasSpace = false
            }
        }
        let line = String(scalars).trimmingCharacters(in: .whitespaces)
        guard line.unicodeScalars.count > maxLineLength else { return line }
        // JSON Schema の maxLength はコードポイント数で数えるため、上限もコードポイントで守る。
        // 書記素の途中では切らない（結合文字や絵文字を壊さない）。
        var truncated = ""
        var count = 0
        for character in line {
            count += character.unicodeScalars.count
            guard count <= maxLineLength else { break }
            truncated.append(character)
        }
        return truncated.trimmingCharacters(in: .whitespaces)
    }

    // MARK: - Recognized lines

    /// 画像から読み取った 1 行。`rect` は画像全体の Image Coordinate（左上原点、実ピクセル）。
    struct RecognizedLine: Equatable {
        var text: String
        var rect: RectValue
        var confidence: Double
    }

    /// 読み取り結果に採用する最低信頼度。低い行は誤読が多く、誤った検索語になるため捨てる。
    static let minimumConfidence = 0.3

    /// 読み取った行を、保存する `visibleText` へ変換する。
    ///
    /// - マスク（`masks`、同じ画像の Image Coordinate）に少しでも重なる行は捨てる。読み取りはマスク適用後の
    ///   画像で行うが、ぼかしの残りから文字が読めてしまった場合にも、隠した情報を指示文へ出さないため。
    /// - 信頼度が低い行を捨て、上から下・同じ行の帯の中は左から右の読み順に並べる。
    static func lines(from recognized: [RecognizedLine], excluding masks: [RectValue]) -> [String]? {
        let kept = recognized.filter { line in
            line.confidence >= minimumConfidence
                && line.rect.width > 0 && line.rect.height > 0
                && !masks.contains { overlaps(line.rect, $0) }
        }
        return normalized(readingOrder(kept).map(\.text))
    }

    /// 縦方向に行の高さの半分以上重なる行を同じ帯とみなし、帯は上から、帯の中は左から並べる。
    static func readingOrder(_ lines: [RecognizedLine]) -> [RecognizedLine] {
        let byTop = lines.enumerated().sorted { lhs, rhs in
            lhs.element.rect.y != rhs.element.rect.y ? lhs.element.rect.y < rhs.element.rect.y : lhs.offset < rhs.offset
        }.map(\.element)
        var bands: [[RecognizedLine]] = []
        for line in byTop {
            if let anchor = bands.last?.first, sameBand(anchor.rect, line.rect) {
                bands[bands.count - 1].append(line)
            } else {
                bands.append([line])
            }
        }
        return bands.flatMap { band in band.sorted { $0.rect.x < $1.rect.x } }
    }

    private static func sameBand(_ a: RectValue, _ b: RectValue) -> Bool {
        let overlap = min(a.y + a.height, b.y + b.height) - max(a.y, b.y)
        return overlap >= min(a.height, b.height) / 2
    }

    private static func overlaps(_ a: RectValue, _ b: RectValue) -> Bool {
        a.x < b.x + b.width && b.x < a.x + a.width && a.y < b.y + b.height && b.y < a.y + a.height
    }
}

// MARK: - Reading target

extension VisibleText {
    /// 文字を読み取る画像と領域。読むのは「いまの画面」を表す画像で、エージェントがソースコードから
    /// 探すのは現在表示されている文字だから。single は source、before/after は before（無ければ after）、
    /// variants は注釈に最初に登録された版。
    struct ReadingTarget: Equatable {
        var asset: ImageAsset
        var rect: RectValue
    }

    static func readingTarget(for annotation: Annotation, in project: ProjectDocument) -> ReadingTarget? {
        func usable(_ rect: RectValue?) -> RectValue? {
            guard let rect, rect.width >= 1, rect.height >= 1, rect.isPersistable else { return nil }
            return rect
        }
        switch project.mode {
        case .single:
            guard let rect = usable(annotation.targetRect),
                  let asset = project.images.first(where: { $0.role == .source && $0.variant == nil }) else { return nil }
            return ReadingTarget(asset: asset, rect: rect)
        case .beforeAfter:
            if let rect = usable(annotation.beforeRect), let asset = project.images.first(where: { $0.role == .before }) {
                return ReadingTarget(asset: asset, rect: rect)
            }
            if let rect = usable(annotation.afterRect), let asset = project.images.first(where: { $0.role == .after }) {
                return ReadingTarget(asset: asset, rect: rect)
            }
            return nil
        case .variants:
            for variantRect in annotation.variantRects ?? [] {
                if let rect = usable(variantRect.rect),
                   let asset = project.images.first(where: { $0.variant?.key == variantRect.variantKey }) {
                    return ReadingTarget(asset: asset, rect: rect)
                }
            }
            return nil
        }
    }

    /// 読み取り領域を画像の範囲へ収め、整数ピクセルへ広げる。画像と重ならなければ nil。
    static func clampedPixelRect(_ rect: RectValue, imageWidth: Int, imageHeight: Int) -> RectValue? {
        guard imageWidth > 0, imageHeight > 0 else { return nil }
        let minX = max(0, (rect.x).rounded(.down))
        let minY = max(0, (rect.y).rounded(.down))
        let maxX = min(CGFloat(imageWidth), (rect.x + rect.width).rounded(.up))
        let maxY = min(CGFloat(imageHeight), (rect.y + rect.height).rounded(.up))
        guard maxX - minX >= 1, maxY - minY >= 1 else { return nil }
        return RectValue(x: minX, y: minY, width: maxX - minX, height: maxY - minY)
    }
}
