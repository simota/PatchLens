import Foundation

/// 注釈の構造化項目（Do Not Change・before/after の文言・数値デルタ・移動先・振る舞い）から、
/// 指示文の下書きを作る（docs/spec/07「指示文の下書き」）。
///
/// 下書きは入力の補助で、構造化項目に既にある事実だけを命令文へ言い換える。種類だけの注釈
/// （layout / spacing / add など、手がかりが無いもの）には作らない（意図を推測して書かない）。
/// 文面は英語の命令形で、Inspector の例文（placeholder）と同じ形にする。
enum InstructionDraft {
    /// 下書きを作れるか、作れるならその文。作れない場合は nil。
    /// - Parameter scale: 対象画像の論理→ピクセル倍率（例: 2.0）。移動量を画面の論理単位と
    ///   スクリーンショットの px の両方で書くために使う。nil・1 以下なら px だけを書く。
    static func draft(for annotation: Annotation, scale: Double? = nil) -> String? {
        let subject = subjectPhrase(for: annotation)

        // 変更禁止は種類を問わず「触らない」の一文になる（constraint ⇔ doNotChange は同期している）。
        if annotation.doNotChange || annotation.type == .constraint {
            return "Keep \(annotation.visibleTextSubject ?? "this area") unchanged."
        }

        var sentences: [String] = []
        let before = cleaned(annotation.before)
        let after = cleaned(annotation.after)

        switch annotation.type {
        case .copy:
            if let after {
                sentences.append(before.map { "Change the text \(quoted($0)) to \(quoted(after))." }
                    ?? "Change the text of \(subject) to \(quoted(after)).")
            }
        case .replace:
            if let after {
                sentences.append("Replace \(before.map(quoted) ?? subject) with \(quoted(after)).")
            }
        case .move:
            if let anchor = annotation.destinationAnchor, let target = cleaned(anchor.relativeTo) {
                sentences.append("Move \(subject) \(placementPhrase(anchor.placement, target: target)).")
            } else if let delta = annotation.moveDelta, let phrase = movePhrase(delta, scale: scale) {
                sentences.append("Move \(subject) \(phrase).")
            }
        case .behavior:
            if let spec = annotation.behaviorSpec, let action = cleaned(spec.action) {
                let condition = cleaned(spec.condition).map { " when \($0)" } ?? ""
                sentences.append("On \(spec.trigger.rawValue)\(condition): \(action).")
            }
        case .remove:
            sentences.append("Remove \(subject).")
        case .layout, .spacing, .style, .resize, .add, .constraint, .note:
            break
        }

        // 数値デルタは種類を問わず出力される（MarkdownRenderer の Delta 行）ため、どの種類でも言い換える。
        if annotation.type != .note, let delta = annotation.numericDelta,
           let phrase = numericPhrase(delta) {
            sentences.append(phrase)
        }

        guard !sentences.isEmpty else { return nil }
        return sentences.joined(separator: " ")
    }

    /// 下書きで指示文を埋められる注釈か（指示文が空で、下書きを作れる）。一括の下書きの対象判定。
    static func canFillEmptyInstruction(_ annotation: Annotation, scale: Double? = nil) -> Bool {
        annotation.instruction.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && draft(for: annotation, scale: scale) != nil
    }

    // MARK: - Phrases

    private static func subjectPhrase(for annotation: Annotation) -> String {
        annotation.visibleTextSubject ?? "this element"
    }

    /// 1 行にまとめ、前後の空白を除く。空なら nil。
    static func cleaned(_ text: String?) -> String? {
        guard let text else { return nil }
        let line = text.components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
            .joined(separator: " ")
        return line.isEmpty ? nil : line
    }

    private static func quoted(_ text: String) -> String { "\"\(text)\"" }

    private static func placementPhrase(_ placement: DestinationAnchor.Placement, target: String) -> String {
        switch placement {
        case .insideStart:  return "to the start of \(target)"
        case .insideCenter: return "to the center of \(target)"
        case .insideEnd:    return "to the end of \(target)"
        case .above:        return "above \(target)"
        case .below:        return "below \(target)"
        case .before:       return "before \(target)"
        case .after:        return "after \(target)"
        case .topLeft:      return "to the top-left corner of \(target)"
        case .topRight:     return "to the top-right corner of \(target)"
        case .bottomLeft:   return "to the bottom-left corner of \(target)"
        case .bottomRight:  return "to the bottom-right corner of \(target)"
        case .center:       return "to the center of \(target)"
        }
    }

    /// 変位（画像 px、dx>0 = 右、dy>0 = 下）を「24px down and 12px left」の形にする。両成分 0 なら nil。
    /// 倍率が 1 より大きい画像では、コード上の値と取り違えないよう論理単位（pt）を先に書き、px を添える。
    static func movePhrase(_ delta: MoveDelta, scale: Double?) -> String? {
        let dx = Int(delta.dx.rounded())
        let dy = Int(delta.dy.rounded())
        guard dx != 0 || dy != 0 else { return nil }
        var parts: [String] = []
        if dy != 0 { parts.append(amount(abs(dy), scale: scale) + (dy > 0 ? " down" : " up")) }
        if dx != 0 { parts.append(amount(abs(dx), scale: scale) + (dx > 0 ? " right" : " left")) }
        return parts.joined(separator: " and ")
    }

    private static func amount(_ pixels: Int, scale: Double?) -> String {
        guard let scale, scale.isFinite, scale > 1 else { return "\(pixels)px" }
        let points = Double(pixels) / scale
        return "\(number(points))pt (\(pixels)px in the screenshot)"
    }

    /// 「Increase margin-top from 8px to 32px.」。プロパティ名が空なら nil。
    static func numericPhrase(_ delta: NumericDelta) -> String? {
        guard let property = cleaned(delta.property),
              delta.beforeValue.isFinite, delta.afterValue.isFinite else { return nil }
        let unit = cleaned(delta.unit) ?? ""
        let before = number(delta.beforeValue) + unit
        let after = number(delta.afterValue) + unit
        if delta.afterValue == delta.beforeValue {
            return "Keep \(property) at \(after)."
        }
        let verb = delta.afterValue > delta.beforeValue ? "Increase" : "Decrease"
        return "\(verb) \(property) from \(before) to \(after)."
    }

    /// 整数ならそのまま、それ以外は小数点以下 2 桁まで（末尾の 0 を除く）。Markdown の Delta 行と矛盾しない桁。
    private static func number(_ value: Double) -> String {
        if let integer = Int(exactly: value) { return String(integer) }
        guard abs(value) < 1e12 else { return String(value) }
        let rounded = (value * 100).rounded() / 100
        if let integer = Int(exactly: rounded) { return String(integer) }
        var text = String(format: "%.2f", rounded)
        while text.hasSuffix("0") { text.removeLast() }
        return text
    }
}

private extension Annotation {
    /// 画面上の文字（1 行目）で対象を名指しする: `the "Sign in" element`。無ければ nil。
    var visibleTextSubject: String? {
        guard let first = VisibleText.normalized(visibleText)?.first,
              let line = InstructionDraft.cleaned(first) else { return nil }
        return "the \"\(line)\" element"
    }
}
