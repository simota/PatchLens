import Foundation
import CoreGraphics

/// 人間向けレビュー用 `human_summary.md` を生成する Markdown レンダラ（docs/spec/18）。
///
/// 既存 `MarkdownRenderer`（LLM 向け `instructions.md`）と並列クラス：
/// 同じ `ProjectDocument` を入力に取り、出力テンプレートだけが違う。`if humanReadable` 分岐を
/// 既存クラスに混ぜず、文体マッピング（spec/18 §文体ガイド）をこちらに集約することで
/// テスト容易性と文体の純度を保つ。
///
/// 章構成（spec/18 §章構成）:
/// 1. タイトル + 更新日時 / モード / 画面
/// 2. 概要（goal）
/// 3. サマリー（件数 / type 別内訳 / 優先度 / 保護領域 / Correspondence）
/// 4. 変更詳細（confirmed 注釈、move は 1 行圧縮、座標は <details> 折りたたみ）
/// 5. 変更しない範囲（constraint 注釈）
/// 6. 補足（note / Directive / Correspondence / Conformance）
///
/// `status != confirmed` は LLM 向けと同様に除外。並び順は `MarkdownRenderer.sortedChangeAnnotations`
/// を再利用（priority 降順、同 priority 内は ID 昇順）。
struct HumanSummaryRenderer {

    private let localizer = HumanReadableLocalizer()

    /// `human_summary.md` 本文を生成する。
    /// - Parameters:
    ///   - project: 出力対象プロジェクト。
    ///   - imageSize: 注釈座標の基準となる画像実ピクセル寸法（座標表記の補足用）。
    ///   - now: 「更新日時」表記に使う Date（テスト固定用に注入可能）。
    func render(project: ProjectDocument, imageSize: CGSize = .zero, now: Date = Date()) throws -> String {
        var lines: [String] = []
        // 注釈の内部 ID → 表示ラベル（配列順 A1..An）。各セクションで共有する。
        let labels = project.annotationDisplayLabels
        // 1. タイトル + 更新日時 / モード / 画面
        appendTitleAndMeta(project: project, now: now, to: &lines)
        // 2. 概要
        appendOverview(project: project, to: &lines)
        // 3. サマリー
        appendSummary(project: project, to: &lines)
        // 4. 変更詳細
        appendChanges(project: project, imageSize: imageSize, labels: labels, to: &lines)
        // 5. 変更しない範囲
        appendConstraints(project: project, labels: labels, to: &lines)
        // 6. 補足
        appendNotes(project: project, to: &lines)

        // 末尾改行は `instructions.md` と同じ規約（write 時の trailing newline は呼び出し側で扱う）。
        return lines.joined(separator: "\n")
    }

    // MARK: - 1. タイトル / 更新日時 / モード / 画面

    private func appendTitleAndMeta(project: ProjectDocument, now: Date, to lines: inout [String]) {
        // 見出し・メタ行へ埋め込む 1 行フィールドは改行を畳み、後続行を見出しや箇条書きにさせない。
        let title = oneLine(project.title).trimmingCharacters(in: .whitespacesAndNewlines)
        lines.append("# \(title.isEmpty ? "UI 修正依頼" : title)")
        lines.append("")

        let updated = formatTimestampJa(now)
        let modeLabel = localizer.modeLabelJa(project.mode)
        let screenName = oneLine(project.screenName).trimmingCharacters(in: .whitespacesAndNewlines)
        let screenPart = screenName.isEmpty ? "未設定" : screenName
        lines.append("更新日時: \(updated) ／ モード: \(modeLabel) ／ 画面: \(screenPart)")
        lines.append("")
    }

    /// 「2026-06-07 12:08」形式のローカル表記。Locale 固定（en_US_POSIX）+ UTC ではなく、
    /// レビュー会議資料として読ませる目的なので Locale.current / TimeZone.current を使う。
    private func formatTimestampJa(_ date: Date) -> String {
        let fmt = DateFormatter()
        fmt.locale = Locale(identifier: "ja_JP")
        fmt.dateFormat = "yyyy-MM-dd HH:mm"
        return fmt.string(from: date)
    }

    // MARK: - 2. 概要

    private func appendOverview(project: ProjectDocument, to lines: inout [String]) {
        lines.append("## 概要")
        lines.append("")
        let goal = project.goal.trimmingCharacters(in: .whitespacesAndNewlines)
        if goal.isEmpty {
            lines.append("_(目的が未設定)_")
        } else {
            lines.append(MarkdownRenderer.markdownBlock(goal))
        }
        let preparedBy = oneLine(project.preparedBy).trimmingCharacters(in: .whitespacesAndNewlines)
        if !preparedBy.isEmpty {
            lines.append("")
            lines.append("作成者: \(preparedBy)")
        }
        // 画面全体のコード上の手がかり（経路・画面のファイル）。依頼者が入力した場合だけ出す。
        if let hints = codeHintsJa(project.codeHints) {
            lines.append("")
            lines.append("コード上の手がかり（画面全体）: \(hints)")
        }
        lines.append("")
    }

    // MARK: - 3. サマリー

    private func appendSummary(project: ProjectDocument, to lines: inout [String]) {
        let confirmed = project.annotations.filter { $0.status == .confirmed }
        // note は「変更詳細」ではなく「補足」に書くため、変更件数・優先度からは除いて別行で数える。
        // 合計（変更 + メモ）は instructions.md の Summary / ハンドオフの件数と一致する。
        let notes = confirmed.filter { !$0.doNotChange && $0.type == .note }
        let changes = confirmed.filter { !$0.doNotChange && $0.type != .note }
        let constraints = confirmed.filter { $0.doNotChange }

        lines.append("## サマリー")
        lines.append("")

        // 変更件数 + type 別内訳
        if changes.isEmpty {
            lines.append("- 変更: 0 件")
        } else {
            var typeCounts: [AnnotationType: Int] = [:]
            for a in changes {
                typeCounts[a.type, default: 0] += 1
            }
            // type rawValue 昇順で安定化（MarkdownRenderer の typeBreakdown と一致）。
            let breakdown = typeCounts
                .sorted { $0.key.rawValue < $1.key.rawValue }
                .map { "\(localizer.typeLabelJa($0.key)) \($0.value)" }
                .joined(separator: " / ")
            lines.append("- 変更: \(changes.count) 件（\(breakdown)）")
        }

        // 優先度
        let high = changes.filter { $0.priority == .high }.count
        let medium = changes.filter { $0.priority == .medium }.count
        let low = changes.filter { $0.priority == .low }.count
        var priorityParts: [String] = []
        if high > 0   { priorityParts.append("高 \(high)")   }
        if medium > 0 { priorityParts.append("中 \(medium)") }
        if low > 0    { priorityParts.append("低 \(low)")    }
        if !priorityParts.isEmpty {
            lines.append("- 優先度: \(priorityParts.joined(separator: " / "))")
        }

        if !notes.isEmpty {
            lines.append("- メモ: \(notes.count) 件（「補足」に記載）")
        }

        // 保護領域
        lines.append("- 変更しない範囲: \(constraints.count) 件")

        // Correspondence（あるときだけ）
        if !project.correspondences.isEmpty {
            lines.append("- 画像跨ぎ対応: \(project.correspondences.count) 件")
        }

        lines.append("")
    }

    // MARK: - 4. 変更詳細

    private func appendChanges(project: ProjectDocument, imageSize: CGSize,
                               labels: [Annotation.ID: String], to lines: inout [String]) {
        lines.append("## 変更詳細")
        lines.append("")

        // note は変更依頼ではなく「補足」章に書く（spec/18 §章構成）。ここにも含めると同じメモが 2 回出る。
        let changeAnnotations = project.annotations.filter {
            $0.status == .confirmed && !$0.doNotChange && $0.type != .note
        }
        let sorted = MarkdownRenderer.sortedChangeAnnotations(changeAnnotations)

        guard !sorted.isEmpty else {
            // confirmed 0 件は spec/18 §エラー処理：1 行で空表記、Diagnostics は `empty-human-summary`。
            lines.append("変更項目はありません。")
            lines.append("")
            return
        }

        // variants の座標行で内部キー（v1/v2…）でなくユーザー設定ラベルを出すための写像。
        let variantLabels = project.variantLabelsByKey.mapValues(oneLine)
        for (index, annotation) in sorted.enumerated() {
            appendChangeBlock(annotation: annotation, indexOneBased: index + 1,
                              label: labels[annotation.id] ?? annotation.id,
                              variantLabels: variantLabels,
                              variantOverrides: MarkdownRenderer.variantInstructionOverrides(for: annotation, in: project),
                              to: &lines)
        }
    }

    /// 「### 変更 N — <type 日本語> (Aid)」見出しと本文・現状/目標・優先度・座標 <details> を 1 注釈ぶん書き出す。
    /// 見出しは type ラベルのみに簡潔化し、本文（instruction）は直後の箇条書き先頭に置く（重複排除、spec/18 P3）。
    /// `label`: 注釈の表示ラベル（`A1..An`）。見出しの参照記号に使う。
    /// `variantLabels`: variant キー → ユーザー設定ラベル（座標行の版表記に使う）。
    /// `variantOverrides`: 版別に上書きした指示文（instructions.md と同じ規則で選んだもの）。
    private func appendChangeBlock(annotation: Annotation, indexOneBased: Int,
                                   label: String, variantLabels: [String: String],
                                   variantOverrides: [(label: String, instruction: String)],
                                   to lines: inout [String]) {
        let typeLabel = localizer.typeLabelJa(annotation.type)
        let trimmedBody = annotation.instruction
            .trimmingCharacters(in: .whitespacesAndNewlines)
        lines.append("### 変更 \(indexOneBased) — \(typeLabel) (\(label))")
        lines.append("")

        // 本文（自由文。空なら type ベースのプレースホルダ）。
        if !trimmedBody.isEmpty {
            lines.append("- \(MarkdownRenderer.listItemText(trimmedBody))")
        } else {
            lines.append("- _(指示文が未入力)_")
        }

        // variants: 版別に上書きした指示文（docs/spec/16 出力時の優先順位 `variantInstructions[key]` > `instruction`）。
        // instructions.md と同じく、variants モードで版別 rect がある注釈だけに出す。
        for variantOverride in variantOverrides {
            lines.append("- \(MarkdownRenderer.listItemText(variantOverride.label))：\(oneLine(variantOverride.instruction))")
        }

        // move は 1 行圧縮 + Δ 併記（spec/18 §move 注釈の自然文化）。
        if annotation.type == .move {
            if let moveLine = moveSentence(annotation: annotation) {
                lines.append("- \(moveLine)")
            }
        }

        // before / after が埋まっている場合のみ「現状：」「目標：」の 2 行。
        if let before = annotation.before, !before.isEmpty {
            lines.append("- 現状：\(oneLine(before))")
        }
        if let after = annotation.after, !after.isEmpty {
            lines.append("- 目標：\(oneLine(after))")
        }
        if let visible = VisibleText.normalized(annotation.visibleText) {
            lines.append("- 画面上の文字：" + visible.map(MarkdownRenderer.codeSpan).joined(separator: "、"))
        }
        if let hints = codeHintsJa(annotation.codeHints) {
            lines.append("- コード上の手がかり：\(hints)")
        }

        // type=behavior の項目だけを出力する（MarkdownRenderer / JSONRenderer と同じ規則）。
        if annotation.type == .behavior, let behavior = annotation.behaviorSpec {
            lines.append("- イベント：\(behavior.trigger.rawValue)")
            if let condition = behavior.condition, !condition.isEmpty {
                lines.append("- 条件：\(oneLine(condition))")
            }
            lines.append("- 動作：\(oneLine(behavior.action))")
        }

        // numericDelta（spacing/style/resize 等で共用）。
        if let d = annotation.numericDelta {
            let before = formatDouble(d.beforeValue)
            let after = formatDouble(d.afterValue)
            let unit = oneLine(d.unit)
            lines.append("- 数値: \(oneLine(d.property)) \(before)\(unit) → \(after)\(unit)")
        }

        // 優先度
        lines.append("- 優先度：\(localizer.priorityJa(annotation.priority))")

        // 座標は <details> 折りたたみに退避（spec/18 §文体ガイド「座標表現」）。
        let coordLines = coordinateLines(annotation: annotation, variantLabels: variantLabels)
        if !coordLines.isEmpty {
            lines.append("")
            lines.append("<details><summary>座標</summary>")
            lines.append("")
            for c in coordLines {
                lines.append(c)
            }
            lines.append("")
            lines.append("</details>")
        }
        lines.append("")
    }

    /// move 注釈の 1 行サマリー（spec/18 §move 注釈の自然文化）。
    /// `destinationRect` がある場合は Δ を併記。`destinationAnchor` があればアンカー文も書く
    ///（rect と併用されていても落とさない。instructions.md / annotations.json は両方を出す）。
    private func moveSentence(annotation: Annotation) -> String? {
        var parts: [String] = []
        if annotation.destinationRect != nil {
            // Δ (+dx, +dy) を併記。数値変位を主軸にし、アンカーがあれば後ろに続ける。
            if let d = annotation.moveDelta {
                parts.append("移動の変位：Δ (\(signed(d.dx)), \(signed(d.dy)))")
            } else if annotation.destinationAnchor == nil {
                parts.append("移動先：別領域")
            }
        }
        if let anchor = annotation.destinationAnchor {
            parts.append("移動先：\(oneLine(anchor.relativeTo))（\(anchor.placement.rawValue)）")
        }
        return parts.isEmpty ? nil : parts.joined(separator: " ／ ")
    }

    /// 移動量の符号付き Int 表記（dx>=0 で "+8", dx<0 で "-3"）。
    private func signed(_ value: CGFloat) -> String {
        let v = Int(value.rounded())
        return v >= 0 ? "+\(v)" : "\(v)"
    }

    /// 1 注釈の座標を Image Coordinate ベースで列挙する。
    /// 折りたたみ内に置く想定なので 1 行 1 領域を `- 領域：x=... y=...` 形式で書く。
    /// variant 行は内部キー（v1/v2…）でなくユーザー設定ラベルで表記する（他レンダラと一貫）。
    private func coordinateLines(annotation: Annotation, variantLabels: [String: String]) -> [String] {
        var result: [String] = []
        if let r = annotation.targetRect {
            result.append("- 対象：\(rectJa(r))")
        }
        if let r = annotation.beforeRect {
            result.append("- 現状：\(rectJa(r))")
        }
        if let r = annotation.afterRect {
            result.append("- 目標：\(rectJa(r))")
        }
        // 移動先は type=move のときだけ（MarkdownRenderer / JSONRenderer / annotated.png と同じ規則）。
        if annotation.type == .move, let r = annotation.destinationRect {
            result.append("- 移動先：\(rectJa(r))")
        }
        if let vrs = annotation.variantRects, !vrs.isEmpty {
            for vr in vrs {
                let variantLabel = variantLabels[vr.variantKey] ?? vr.variantKey
                result.append("- \(MarkdownRenderer.listItemText(variantLabel))：\(rectJa(vr.rect))")
            }
        }
        return result
    }

    /// `x=660, y=520, 幅 360, 高さ 48 (Image Coordinate)` 形式（spec/18 §文体ガイド 例）。
    /// 座標は切り捨てではなく四捨五入でピクセル整数化する（MarkdownRenderer と同じ規約）。
    private func rectJa(_ r: RectValue) -> String {
        "x=\(Int(r.x.rounded())), y=\(Int(r.y.rounded())), 幅 \(Int(r.width.rounded())), 高さ \(Int(r.height.rounded())) (Image Coordinate)"
    }

    /// Double を整数なら整数で、それ以外は小数で表記する（spec/09 ヒューマンリーダブル変換）。
    private func formatDouble(_ value: Double) -> String {
        Int(exactly: value).map { String($0) } ?? String(value)
    }

    /// 箇条書きの 1 項目へ埋め込む自由文の改行（CR / U+2028 等を含む）を空白へ畳む。
    /// 改行が残ると後続行が別の箇条書きや見出しとして解釈され、文書構造が崩れる
    /// （instructions.md の `MarkdownRenderer.oneLine` と同じ規則）。
    private func oneLine(_ text: String) -> String {
        text.components(separatedBy: .newlines).joined(separator: " ")
    }

    private func firstLineOf(_ text: String) -> String {
        text.split(whereSeparator: { $0.isNewline }).first.map(String.init) ?? text
    }

    /// コード上の手がかりを「ファイル `…`、セレクタ `…`」の形で並べる。無ければ nil。
    private func codeHintsJa(_ hints: [CodeHint]?) -> String? {
        guard let hints = CodeHints.normalized(hints) else { return nil }
        return hints.map { "\(localizer.codeHintKindJa($0.kind)) \(MarkdownRenderer.codeSpan($0.value))" }
            .joined(separator: "、")
    }

    // MARK: - 5. 変更しない範囲

    private func appendConstraints(project: ProjectDocument,
                                   labels: [Annotation.ID: String], to lines: inout [String]) {
        let constraints = project.annotations.filter { $0.doNotChange && $0.status == .confirmed }
        guard !constraints.isEmpty else { return }
        lines.append("## 変更しない範囲")
        lines.append("")
        for c in constraints {
            let label = constraintLabel(annotation: c)
            let cLabel = labels[c.id] ?? c.id
            let reason = c.constraintReason.map { constraintReasonJa($0) } ?? "保護領域"
            // 見出しは指示文の 1 行目なので、本文には 2 行目以降だけを足す（1 行の指示文を二重に書かない）。
            let detail = constraintDetail(annotation: c)
            if detail.isEmpty {
                lines.append("- **\(label)**（\(cLabel)）：\(reason)")
            } else {
                lines.append("- **\(label)**（\(cLabel)）：\(reason) — \(oneLine(detail))")
            }
            if let hints = codeHintsJa(c.codeHints) {
                lines.append("  - コード上の手がかり：\(hints)")
            }
            // 版別に上書きした不変指示（docs/spec/16 の優先順位は constraint にも効く）。
            for variantOverride in MarkdownRenderer.variantInstructionOverrides(for: c, in: project) {
                lines.append("  - \(MarkdownRenderer.listItemText(variantOverride.label))：\(oneLine(variantOverride.instruction))")
            }
            let targets = MarkdownRenderer.variantTargets(for: c, in: project)
            if !targets.isEmpty {
                lines.append("  - 対象版：\(targets.map { supplementalField($0.label) }.joined(separator: ", "))")
                lines.append("")
                lines.append("  <details><summary>座標</summary>")
                lines.append("")
                for target in targets {
                    lines.append("  - \(MarkdownRenderer.listItemText(supplementalField(target.label)))：\(rectJa(target.rect))")
                }
                lines.append("")
                lines.append("  </details>")
                lines.append("")
            }
        }
        lines.append("")
    }

    private func constraintLabel(annotation: Annotation) -> String {
        // instruction の 1 行目を見出しに使う。空なら type ベースのラベル「保護」。
        let trimmed = annotation.instruction
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty { return localizer.typeLabelJa(annotation.type) }
        return firstLineOf(trimmed)
    }

    /// 指示文の 2 行目以降（見出しに使った 1 行目を除く）。1 行だけなら空。
    private func constraintDetail(annotation: Annotation) -> String {
        annotation.instruction
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .split(whereSeparator: { $0.isNewline })
            .dropFirst()
            .joined(separator: " ")
            .trimmingCharacters(in: .whitespaces)
    }

    private func constraintReasonJa(_ reason: ConstraintReason) -> String {
        switch reason {
        case .brandLock:     return "ブランド要件"
        case .legalLock:     return "法務要件"
        case .layoutLock:    return "レイアウト固定"
        case .accessibility: return "アクセシビリティ"
        case .dataIntegrity: return "データ整合性"
        case .other:         return "その他"
        }
    }

    // MARK: - 6. 補足

    private func appendNotes(project: ProjectDocument, to lines: inout [String]) {
        // サマリーの「メモ」件数と同じ条件。変更禁止のメモは「変更しない範囲」に書くため、ここへ重ねて出さない。
        let notes = project.annotations.filter {
            $0.status == .confirmed && !$0.doNotChange && $0.type == .note
        }
        let hasConformance = !project.verdicts.isEmpty
        guard !notes.isEmpty || hasConformance
                || !project.directives.isEmpty || !project.correspondences.isEmpty else { return }

        lines.append("## 補足")
        lines.append("")
        for n in notes {
            let body = n.instruction
                .trimmingCharacters(in: .whitespacesAndNewlines)
            // variants の版別に上書きしたメモも落とさない（instructions.md / annotations.json と同じ内容）。
            // 変更しない範囲の項目と同じく、版ラベル付きで字下げして書く。
            let overrides = MarkdownRenderer.variantInstructionOverrides(for: n, in: project)
            if body.isEmpty && overrides.isEmpty { continue }
            lines.append("- \(body.isEmpty ? "_(指示文が未入力)_" : MarkdownRenderer.listItemText(body))")
            for variantOverride in overrides {
                lines.append("  - \(MarkdownRenderer.listItemText(variantOverride.label))：\(oneLine(variantOverride.instruction))")
            }
        }

        appendDirectives(project: project, to: &lines)
        appendCorrespondences(project: project, to: &lines)

        if hasConformance {
            lines.append("")
            lines.append("### 検証結果")
            lines.append("")
            let satisfied = project.verdicts.filter { $0.verdict == .satisfied }.count
            let violated  = project.verdicts.filter { $0.verdict == .violated }.count
            let unclear   = project.verdicts.filter { $0.verdict == .unclear }.count
            lines.append("- 達成: \(satisfied) 件 ／ 未達: \(violated) 件 ／ 判定不能: \(unclear) 件")
        }
        lines.append("")
    }

    /// レビュー担当者も全体方針の範囲・除外・完了条件を同じモデルから確認できるようにする。
    /// 自由文は翻訳・要約せず保持し、既存の一行フィールド／箇条書きの整形規則を使う。
    private func appendDirectives(project: ProjectDocument, to lines: inout [String]) {
        guard !project.directives.isEmpty else { return }
        // 除外参照ごとに全注釈の写像を作り直さず、表示ラベルと removed の規則を共有する。
        let labels = project.annotationDisplayLabels
        lines.append("")
        lines.append("### 全体のデザイン方針")
        for directive in project.directives {
            lines.append("")
            lines.append("#### \(supplementalField(directive.id)) — \(directiveTypeJa(directive.type))")
            lines.append("")
            lines.append("- 適用範囲：\(directiveScopeJa(directive.appliesTo))")
            if !directive.excludes.isEmpty {
                let excludes = directive.excludes.map { supplementalField(labels[$0] ?? "\($0) (removed)") }
                lines.append("- 除外：\(excludes.joined(separator: ", "))")
            }
            if let reference = directive.referenceStyle {
                if let preset = reference.named {
                    lines.append("- 参照スタイル：\(preset.displayName)")
                    lines.append("- スタイルの特徴：\(supplementalField(preset.character))")
                    if !preset.tokenSignature.isEmpty {
                        let tokens = preset.tokenSignature.map { "\($0.token)=\($0.value)" }
                        lines.append("- 参照トークン：\(tokens.joined(separator: "; "))")
                    }
                    if let caution = preset.accessibilityCaution {
                        lines.append("- アクセシビリティ上の注意：\(supplementalField(caution))")
                    }
                }
                if let imageID = reference.referenceImageId {
                    lines.append("- 参照画像：\(supplementalField(imageID))")
                }
                if let note = reference.note, !note.isEmpty {
                    lines.append("- 参照の補足：\(supplementalField(note))")
                }
            }
            if !directive.tokenIntents.isEmpty {
                lines.append("- トークン変更：")
                for token in directive.tokenIntents {
                    var line = "  - \(MarkdownRenderer.listItemText(supplementalField(token.token)))：\(supplementalField(token.direction))"
                    if let target = token.target { line += " → \(supplementalField(target))" }
                    if let scale = token.scale { line += "（\(supplementalField(scale))）" }
                    lines.append(line)
                }
            }
            if !directive.doNot.isEmpty {
                lines.append("- 禁止事項：")
                for item in directive.doNot { lines.append("  - \(MarkdownRenderer.listItemText(supplementalField(item)))") }
            }
            if !directive.acceptanceCriteria.isEmpty {
                lines.append("- 受入基準：")
                for item in directive.acceptanceCriteria { lines.append("  - \(MarkdownRenderer.listItemText(supplementalField(item)))") }
            }
            if let note = directive.note, !note.isEmpty {
                lines.append("- 補足：\(supplementalField(note))")
            }
            lines.append("- 優先度：\(localizer.priorityJa(directive.priority))")
        }
    }

    private func supplementalField(_ text: String) -> String {
        MarkdownRenderer.inlineFieldText(text)
    }

    private func directiveTypeJa(_ type: DirectiveType) -> String {
        switch type {
        case .modernize:           return "モダン化"
        case .restyle:             return "スタイル変更"
        case .rebrand:             return "ブランド変更"
        case .densityChange:       return "密度調整"
        case .accessibilityUplift:  return "アクセシビリティ改善"
        case .darkMode:            return "ダークモード"
        case .custom:              return "カスタム"
        }
    }

    private func directiveScopeJa(_ scope: DirectiveScope) -> String {
        switch scope.scope {
        case .wholeImage:
            return "画像全体"
        case .region:
            return scope.regionRect.map { "指定領域（\(rectJa($0))）" } ?? "指定領域（座標未設定）"
        case .componentClass:
            return "コンポーネント：\(scope.componentClass.map(supplementalField) ?? "未設定")"
        }
    }

    /// 基準と対象の向きは変更せず、構造化された parity と元の指示を一緒に渡す。
    /// 座標内の kind=value は、同じ表示ラベルの画像が複数あっても参照を区別するために残す。
    private func appendCorrespondences(project: ProjectDocument, to lines: inout [String]) {
        guard !project.correspondences.isEmpty else { return }
        let variantLabels = project.variantLabelsByKey
        lines.append("")
        lines.append("### 画像間の対応")
        for correspondence in project.correspondences {
            let reference = supplementalField(correspondence.reference.imageRef.label(variantLabels: variantLabels))
            let target = supplementalField(correspondence.target.imageRef.label(variantLabels: variantLabels))
            lines.append("")
            lines.append("#### \(supplementalField(correspondence.id)) — \(localizer.parityLabelJa(correspondence.parity))（\(correspondence.parity.label)）")
            lines.append("")
            lines.append("- 基準 → 対象：\(reference) → \(target)")
            lines.append("- 対応方針：\(correspondenceActionJa(correspondence.parity, reference: reference, target: target))")
            if let detail = correspondence.detail {
                lines.append("- 補足：\(supplementalField(detail))")
            }
            lines.append("- 優先度：\(localizer.priorityJa(correspondence.priority))")
            lines.append("")
            lines.append("<details><summary>座標</summary>")
            lines.append("")
            lines.append("- 基準（\(reference) / \(supplementalField(correspondence.reference.imageRef.display))）：\(rectJa(correspondence.reference.rect))")
            lines.append("- 対象（\(target) / \(supplementalField(correspondence.target.imageRef.display))）：\(rectJa(correspondence.target.rect))")
            lines.append("")
            lines.append("</details>")
        }
    }

    private func correspondenceActionJa(_ parity: ParityKind, reference: String, target: String) -> String {
        switch parity {
        case .missing:     return "\(reference) にある要素を \(target) に追加する。"
        case .mismatch:    return "\(target) を \(reference) に合わせる。"
        case .extra:       return "\(reference) にない余分な要素を \(target) から取り除く。"
        case .shouldMatch: return "\(target) と \(reference) を揃える。"
        }
    }
}
