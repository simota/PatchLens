import Foundation
import CoreGraphics

/// コーディングエージェントに貼り付けやすい instructions.md を生成する（docs/spec/09）。
struct MarkdownRenderer {

    // MARK: - Priority sort (M-2): high → medium → low, stable tiebreak on id

    /// change アノテーションを priority 降順で安定ソートする。同 priority 内は入力（= `annotations`
    /// 配列＝表示ラベル）順を保持する。これにより同 priority の変更は表示ラベル順（A1, A2, A3 …）で並ぶ。
    /// 内部 ID 順ではなく配列順でタイブレークする点に注意（表示ラベルは配列順から導出されるため）。
    static func sortedChangeAnnotations(_ annotations: [Annotation]) -> [Annotation] {
        annotations.enumerated().sorted { lhs, rhs in
            let lp = priorityRank(lhs.element.priority)
            let rp = priorityRank(rhs.element.priority)
            if lp != rp { return lp < rp }
            return lhs.offset < rhs.offset
        }.map(\.element)
    }

    private static func priorityRank(_ p: AnnotationPriority) -> Int {
        switch p {
        case .high:   return 0
        case .medium: return 1
        case .low:    return 2
        }
    }

    // MARK: - Variant overrides

    /// 版別に上書きした指示文（版ラベル, 指示文）。docs/spec/16 の優先順位 `variantInstructions[key]` >
    /// `instruction` は変更にも constraint（doNotChange）にも効くため、instructions.md と
    /// human_summary.md はどちらの節でもこの規則で出す。variants モードで版別 rect を持つ注釈だけが対象。
    /// 版ラベルが見つからなければ variant キーで代替する。テキストの整形は呼び出し側が行う。
    static func variantInstructionOverrides(
        for annotation: Annotation, in project: ProjectDocument
    ) -> [(label: String, instruction: String)] {
        guard project.mode == .variants, let rects = annotation.variantRects, !rects.isEmpty,
              let overrides = annotation.variantInstructions else { return [] }
        let labels = project.variantLabelsByKey
        return overrides.map { (label: labels[$0.variantKey] ?? $0.variantKey, instruction: $0.instruction) }
    }

    /// 版別の指示文がなくても、保護領域がどの版の矩形かを両 Markdown に残す。
    /// 指示文の有無ではなく variantRects を根拠にし、他モードに残った版情報は出力しない。
    static func variantTargets(
        for annotation: Annotation, in project: ProjectDocument
    ) -> [(label: String, rect: RectValue)] {
        guard project.mode == .variants, let rects = annotation.variantRects else { return [] }
        let labels = project.variantLabelsByKey
        return rects.map { (label: labels[$0.variantKey] ?? $0.variantKey, rect: $0.rect) }
    }

    // MARK: - Field formatting

    /// ユーザー入力テキスト（instruction / detail / note）の改行を空白に正規化する。
    /// 改行が混ざると 1 行フィールドの契約が壊れ、見出し行注入も起こり得る
    /// （SheetRenderer+HumanReadable の吹き出し正規化と同じ規則）。
    private func oneLine(_ text: String) -> String {
        text.components(separatedBy: .newlines).joined(separator: " ")
    }

    /// 複数行を許すユーザー入力（goal）を段落として埋め込む。改行は保持し、後続のセクションを
    /// 乗っ取る行頭構文（`## …`・setext の `---` / `===`・コードフェンス・HTML ブロック）だけを
    /// エスケープする。閉じないフェンスや `<!--` は以降の文書全体をコードやコメントにしてしまう。
    static func markdownBlock(_ text: String) -> String {
        text.replacingOccurrences(of: "\r\n", with: "\n")
            .components(separatedBy: .newlines)
            .map(escapingBlockSyntax)
            .joined(separator: "\n")
    }

    /// 箇条書き記号の直後に置く自由文を 1 行へ畳み、行頭のブロック構文をエスケープする。
    /// `- # Hero` は項目内の見出しに、`- ---` は罫線になって本文が消え、行頭のフェンスは
    /// 項目末までをコードにする。ラベル（`- A1: …` 等）が先に来る行は対象外。
    static func listItemText(_ text: String) -> String {
        escapingBlockSyntax(text.components(separatedBy: .newlines).joined(separator: " "))
    }

    /// 追加の補足・対象版フィールドへ埋め込む値。改行を畳み、HTML をタグとして解釈させない。
    /// 固定ラベルの後ろでも `<script>` や `</details>` は意味を持つため、行頭の保護とは別に行う。
    /// 既存フィールドの表記は変更せず、この helper を使う新しい表示にだけ適用する。
    static func inlineFieldText(_ text: String) -> String {
        text.components(separatedBy: .newlines).joined(separator: " ")
            .replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
    }

    private static func escapingBlockSyntax(_ line: String) -> String {
        let indent = line.prefix { $0 == " " }
        // 4 桁以上のインデントはコードブロックになり、見出しとしては解釈されない。
        guard indent.count <= 3 else { return line }
        let body = line.dropFirst(indent.count)
        guard let first = body.first else { return line }
        var opensBlock = false
        if first == "#" {
            let hashes = body.prefix { $0 == "#" }
            let rest = body.dropFirst(hashes.count)
            opensBlock = hashes.count <= 6 && (rest.first.map { $0 == " " || $0 == "\t" } ?? true)
        } else if first == "=" || first == "-" {
            opensBlock = body.trimmingCharacters(in: .whitespaces).allSatisfy { $0 == first }
        } else if first == "`" || first == "~" {
            opensBlock = body.prefix { $0 == first }.count >= 3
        } else if first == "<" {
            opensBlock = true
        }
        return opensBlock ? String(indent) + "\\" + String(body) : line
    }

    /// 座標値をピクセル整数で出力する（切り捨てではなく四捨五入）。
    private func px(_ value: CGFloat) -> Int {
        Int(value.rounded())
    }

    /// copy/replace 等の現状・目標テキスト（before/after）を出力する（両分岐で共用）。
    /// HumanSummaryRenderer の「現状：/目標：」と同じ採用規則（非 nil かつ非空のときのみ）。
    private func appendBeforeAfterLines(_ annotation: Annotation, to lines: inout [String]) {
        if let before = annotation.before, !before.isEmpty {
            lines.append("Before: \(oneLine(before))")
        }
        if let after = annotation.after, !after.isEmpty {
            lines.append("After: \(oneLine(after))")
        }
    }

    /// 領域内に表示されている文字列を、検索語としてそのまま使えるコードスパンで並べる
    /// （例: Visible text: `Sign in`, `Forgot password?`）。無ければ nil。
    static func visibleTextLine(_ annotation: Annotation) -> String? {
        guard let lines = VisibleText.normalized(annotation.visibleText) else { return nil }
        return "Visible text: " + lines.map(codeSpan).joined(separator: ", ")
    }

    /// コード上の手がかりを、種類ごとの接頭辞つきコードスパンで並べる
    /// （例: Code hints: file `src/LoginForm.tsx`, selector `.btn-primary`）。無ければ nil。
    /// `label` は変更ごとの行（`Code hints`）と画面全体の行（`Code hints (screen)`）で変える。
    static func codeHintsLine(_ hints: [CodeHint]?, label: String = "Code hints") -> String? {
        guard let hints = CodeHints.normalized(hints) else { return nil }
        return "\(label): " + hints.map { "\($0.kind.prefix) \(codeSpan($0.value))" }.joined(separator: ", ")
    }

    /// CommonMark のコードスパン。本文中の最長のバッククォート連続より 1 つ長い区切りで囲み、
    /// 区切りと接する端のバッククォート・空白は空白 1 つで離す（表示時に除かれる）。
    static func codeSpan(_ text: String) -> String {
        var longestRun = 0
        var run = 0
        for character in text {
            run = character == "`" ? run + 1 : 0
            longestRun = max(longestRun, run)
        }
        let fence = String(repeating: "`", count: longestRun + 1)
        let needsPadding = text.hasPrefix("`") || text.hasSuffix("`")
            || (text.hasPrefix(" ") && text.hasSuffix(" ") && !text.allSatisfy { $0 == " " })
        return fence + (needsPadding ? " \(text) " : text) + fence
    }

    /// move 注釈の移動先・変位行を出力する（single/beforeAfter と variants の両分岐で共用）。
    private func appendMoveLines(_ annotation: Annotation, to lines: inout [String]) {
        guard annotation.type == .move else { return }
        if let dest = annotation.destinationRect {
            lines.append("Move to: x=\(px(dest.x)), y=\(px(dest.y)), w=\(px(dest.width)), h=\(px(dest.height))")
        }
        if let anchor = annotation.destinationAnchor {
            lines.append("Move to: \(oneLine(anchor.relativeTo)) (\(anchor.placement.rawValue))")
        }
        if let delta = annotation.moveDelta {
            lines.append("Delta: dx=\(px(delta.dx)), dy=\(px(delta.dy))")
        }
    }

    // MARK: - Render

    /// Public entry point. imageSize: ソース画像の実ピクセル寸法（0×0 = 不明）。
    /// scale: ソース ImageAsset の論理→ピクセル倍率（例: 2.0 = Retina）。manifest.json の image.scale と同じ値。
    /// nil のときは未知として Canvas 行に付記しない（呼び出し側に画像が無い等）。
    func render(project: ProjectDocument, imageSize: CGSize = .zero, scale: Double? = nil) throws -> String {
        // 内部 ID → 表示ラベル（A1..An）。見出し・constraint・relation・residual 参照すべてに使う。
        let labels = project.annotationDisplayLabels
        var lines: [String] = []
        lines.append("# UI Change Request")
        lines.append("")
        lines.append("## Goal")
        lines.append(project.goal.isEmpty ? "_(not set)_" : Self.markdownBlock(project.goal))
        lines.append("")

        // Conformance-Driven Re-Request: 2 ラウンド目以降のみ収束コンテキストを明示する。
        // round == 1（初回依頼）では出力しないため、既存の instructions.md は byte 不変。
        if project.round > 1 {
            let lastResidual = project.roundHistory.last?.residualIDs ?? []
            lines.append("## Follow-up Request (Round \(project.round))")
            lines.append("This is a follow-up to a previous request. Apply only the changes below; "
                + "areas already correct are marked under \"Do not change\" and must not regress.")
            if !lastResidual.isEmpty {
                // 削除済み注釈の内部 ID は生存注釈の表示ラベルと同じ書式になり得るため、
                // 素通しせず `(removed)` 付きで区別する。
                let residualLabels = VerifyContract.sortedAnnotationIDs(lastResidual)
                    .map(project.annotationDisplayLabel(for:))
                lines.append("Carried over from the previous round: \(residualLabels.joined(separator: ", ")).")
            }
            lines.append("")
        }

        // M-1: Canvas size line (image pixel coordinates, origin top-left).
        // Scale is appended when known so an agent doesn't have to cross-reference manifest.json
        // for a value that belongs right next to the pixel dimensions it scales.
        let w = Int(imageSize.width)
        let h = Int(imageSize.height)
        var canvasLine = "Canvas: \(w) x \(h) (image pixels, origin top-left)"
        if let scale, scale > 0 {
            canvasLine += String(format: ", scale %.1fx", scale)
        }
        lines.append(canvasLine)
        // 画面全体のコード上の手がかり（経路・画面のファイル）。無ければ行ごと出さない（既存出力は不変）。
        if let screenHints = Self.codeHintsLine(project.codeHints, label: "Code hints (screen)") {
            lines.append(screenHints)
        }
        lines.append("")

        // Global Design Direction: 大域指示を局所変更の前に出力する（docs/spec/14）。
        // 参照スタイルのキャラクターとトークン署名も併記し、LLM が方向性を具体的に解釈できるようにする。
        appendDirectives(project.directives, labels: labels, to: &lines)

        // Summary: confirmed 注釈の機械可読集計 + 人間向け平易要約（## Changes の直前）。
        appendSummary(project: project, to: &lines)

        lines.append("## Changes")

        // M-2: deterministic priority order
        let changeAnnotations = project.annotations.filter { $0.status == .confirmed && !$0.doNotChange }
        let sorted = MarkdownRenderer.sortedChangeAnnotations(changeAnnotations)

        for annotation in sorted {
            lines.append("")
            lines.append("### \(labels[annotation.id] ?? annotation.id) - \(annotation.type.rawValue.capitalized)")

            // variants モード: 版別の指示文 + Applies to + 版別箇条書き（docs/spec/16 Change List 出力）。
            if project.mode == .variants, let variantRects = annotation.variantRects, !variantRects.isEmpty {
                // 有効な variantKey からラベルを解決（images 配列から引く）。
                let variantLabelMap = project.variantLabelsByKey.mapValues(oneLine)
                let appliesLabels = variantRects
                    .map { variantLabelMap[$0.variantKey] ?? $0.variantKey }
                    .joined(separator: ", ")
                lines.append("Instruction: \(oneLine(annotation.instruction))")
                lines.append("Applies to: \(appliesLabels)")
                // 版別 rect を各 variant の Image Coordinate で出力する。
                for vr in variantRects {
                    let label = variantLabelMap[vr.variantKey] ?? vr.variantKey
                    let r = vr.rect
                    lines.append("Rect (\(label)): x=\(px(r.x)), y=\(px(r.y)), w=\(px(r.width)), h=\(px(r.height))")
                }
                // 版別指示文オーバーライドがある場合のみ箇条書きを展開する（仕様 Change List 出力）。
                for variantOverride in Self.variantInstructionOverrides(for: annotation, in: project) {
                    // label はユーザー入力で行頭に来るため、見出し・HTML ブロック等の構文をエスケープする。
                    lines.append("- \(Self.listItemText(variantOverride.label)): \(oneLine(variantOverride.instruction))")
                }
                // move: variants でも JSONRenderer と同様に移動先(To)と変位(Delta)を明示する。
                appendMoveLines(annotation, to: &lines)
            } else {
                // single / beforeAfter モード（従来どおり）。
                lines.append("Instruction: \(oneLine(annotation.instruction))")
                // M-1: emit coords for single and beforeAfter modes
                if let rect = annotation.targetRect {
                    lines.append("Target: x=\(px(rect.x)), y=\(px(rect.y)), w=\(px(rect.width)), h=\(px(rect.height))")
                }
                if let rect = annotation.beforeRect {
                    lines.append("BeforeRect: x=\(px(rect.x)), y=\(px(rect.y)), w=\(px(rect.width)), h=\(px(rect.height))")
                }
                if let rect = annotation.afterRect {
                    lines.append("AfterRect: x=\(px(rect.x)), y=\(px(rect.y)), w=\(px(rect.width)), h=\(px(rect.height))")
                }
                // move: 移動元(From=Target above) → 移動先(To) と変位(Delta)を明示する（docs/spec/09）。
                appendMoveLines(annotation, to: &lines)
            }
            // copy/replace の現状・目標テキスト: HumanSummaryRenderer と同様に明示出力する
            // （ReadabilityDiagnostics も欠落を警告するフィールドのため、出力から落とさない）。
            appendBeforeAfterLines(annotation, to: &lines)
            if let visible = Self.visibleTextLine(annotation) {
                lines.append(visible)
            }
            if let hints = Self.codeHintsLine(annotation.codeHints) {
                lines.append(hints)
            }
            // behaviorSpec は type=behavior の構造化項目（docs/spec/07）。type を変えた後に残った値は
            // Inspector に表示されないため、move の移動先と同じく type で出力を絞る。
            if annotation.type == .behavior, let behavior = annotation.behaviorSpec {
                lines.append("Trigger: \(behavior.trigger.rawValue)")
                if let condition = behavior.condition, !condition.isEmpty {
                    lines.append("Condition: \(oneLine(condition))")
                }
                lines.append("Action: \(oneLine(behavior.action))")
            }
            // 数値デルタ：type を問わず出力する（spacing/style/resize 等で共用）。
            if let d = annotation.numericDelta {
                let before = Int(exactly: d.beforeValue).map { String($0) } ?? String(d.beforeValue)
                let after = Int(exactly: d.afterValue).map { String($0) } ?? String(d.afterValue)
                let unit = oneLine(d.unit)
                lines.append("Delta: \(oneLine(d.property)) \(before)\(unit) -> \(after)\(unit)")
            }
            lines.append("Priority: \(annotation.priority.rawValue.capitalized)")
        }

        // M-2: constraints section LAST。confirmed のみ出力（candidate の漏れを防ぐ。Changes/Relations と一貫）。
        let constraints = project.annotations.filter { $0.doNotChange && $0.status == .confirmed }
        if !constraints.isEmpty {
            lines.append("")
            lines.append("## Do not change")
            for c in constraints {
                // R-5: 構造化理由があれば末尾に "(reason: …)" を付け、なぜ触らないかを明示する。
                let cLabel = labels[c.id] ?? c.id
                if let reason = c.constraintReason {
                    lines.append("- \(cLabel): \(oneLine(c.instruction)) (reason: \(reason.displayName))")
                } else {
                    lines.append("- \(cLabel): \(oneLine(c.instruction))")
                }
                // 版別に上書きした不変指示も落とさない（annotated.png / annotations.json と同じ内容）。
                for variantOverride in Self.variantInstructionOverrides(for: c, in: project) {
                    lines.append("  - \(Self.listItemText(variantOverride.label)): \(oneLine(variantOverride.instruction))")
                }
                // 保護対象の要素もコード上で特定できるよう、画面上の文字を添える。
                if let visible = Self.visibleTextLine(c) {
                    lines.append("  - \(visible)")
                }
                // 保護対象のコード上の所在も渡す（触ってはいけないファイル・コンポーネントを名指しできる）。
                if let hints = Self.codeHintsLine(c.codeHints) {
                    lines.append("  - \(hints)")
                }
                // 共通指示だけの制約でも対象版を特定できるようにする。既存の指示・override 行は保つ。
                let targets = Self.variantTargets(for: c, in: project)
                if !targets.isEmpty {
                    lines.append("  - Applies to: \(targets.map { Self.inlineFieldText($0.label) }.joined(separator: ", "))")
                    for target in targets {
                        let r = target.rect
                        lines.append("  - Rect (\(Self.inlineFieldText(target.label))): x=\(px(r.x)), y=\(px(r.y)), w=\(px(r.width)), h=\(px(r.height))")
                    }
                }
            }
        }

        // ignored は変更指示・PNGには含めないが、理由付き ledger を残して silent omission を防ぐ。
        let excluded = project.annotations.filter { $0.status == .ignored }
        if !excluded.isEmpty {
            lines.append("")
            lines.append("## Excluded from output")
            for annotation in excluded {
                let label = labels[annotation.id] ?? annotation.id
                let trimmed = annotation.exclusionReason?
                    .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                let reason = trimmed.isEmpty ? "Reason not provided (invalid exclusion)" : oneLine(trimmed)
                lines.append("- \(label): \(reason)")
            }
        }

        // Relations section（2注釈間の関係）。両端が確定済み注釈の relation のみ出力する（ダングリング除外）。
        let confirmedIDs = Set(project.annotations.filter { $0.status == .confirmed }.map { $0.id })
        let relations = project.relations.filter {
            confirmedIDs.contains($0.from) && confirmedIDs.contains($0.to)
        }
        if !relations.isEmpty {
            lines.append("")
            lines.append("## Relations")
            for r in relations {
                if let note = r.note, !note.isEmpty {
                    lines.append("- \(r.id): \(oneLine(r.humanInstruction(labels: labels))) — \(oneLine(note))")
                } else {
                    lines.append("- \(r.id): \(oneLine(r.humanInstruction(labels: labels)))")
                }
            }
        }

        // Correspondences section（画像をまたぐ基準→対象の対応・差異指示、docs/spec/17）。
        // LLM 視認性のためラベル付きフィールド形式（What / Detail / Where / Priority）で出力する。
        // 基底文と自由文は連結せず分離することで、機械抽出と人間読解の両方を最適化する。
        if !project.correspondences.isEmpty {
            // variant キー → ユーザー設定ラベル。エンドポイント表示・基底文に焼き込む（内部キーを見せない）。
            let variantLabels = project.variantLabelsByKey.mapValues(oneLine)
            lines.append("")
            lines.append("## Correspondences")
            for c in project.correspondences {
                lines.append("")
                let ref = c.reference
                let tgt = c.target
                let refR = ref.rect
                let tgtR = tgt.rect
                let refDisplay = ref.imageRef.label(variantLabels: variantLabels)
                let tgtDisplay = tgt.imageRef.label(variantLabels: variantLabels)
                // ヘッダ: "### C1   MISMATCH   App ← Web"
                lines.append("### \(c.id)   \(c.parity.label)   \(tgtDisplay) ← \(refDisplay)")
                // What: 行頭にアクション動詞アンカー（ADD/ALIGN/REMOVE/MATCH）+ 基底文
                lines.append("- **What:** \(c.actionVerb) — \(c.baseSentence(variantLabels: variantLabels))")
                // Detail: 自由文があるときのみ。基底文との連結を避け、ユーザー入力差別化情報を独立化。
                if let detail = c.detail {
                    lines.append("- **Detail:** \(oneLine(detail))")
                }
                // Where: 基準 / 対象座標を 1 行に併記（";" 区切り）。画像参照と rect を一意に紐付ける。
                let refCoords = "\(refDisplay) @ x=\(px(refR.x)), y=\(px(refR.y)), w=\(px(refR.width)), h=\(px(refR.height))"
                let tgtCoords = "\(tgtDisplay) @ x=\(px(tgtR.x)), y=\(px(tgtR.y)), w=\(px(tgtR.width)), h=\(px(tgtR.height))"
                lines.append("- **Where:** \(refCoords); \(tgtCoords)")
                lines.append("- **Priority:** \(c.priority.rawValue.capitalized)")
            }
        }

        appendCompletionClause(project: project, labels: labels, to: &lines)

        return lines.joined(separator: "\n")
    }

    // MARK: - When you are done (契約の結び)

    /// 契約の最後に ID ごとの報告形式を求める。Do not change も報告対象にし、契約の両半分を同じ重さで閉じる。
    /// 指定するのは報告の形だけで、エージェントの結果は約束しない。報告する項目が無ければ節ごと出力しない。
    private func appendCompletionClause(project: ProjectDocument, labels: [String: String], to lines: inout [String]) {
        let confirmed = project.annotations.filter { $0.status == .confirmed }
        // 非アクションの note は変更依頼ではないため報告対象にしない（Conformance の採点対象と同じ線引き）。
        let changeIDs = MarkdownRenderer.sortedChangeAnnotations(confirmed.filter { !$0.doNotChange && $0.type != .note })
            .map { labels[$0.id] ?? $0.id } + project.correspondences.map(\.id)
        let constraintIDs = confirmed.filter(\.doNotChange).map { labels[$0.id] ?? $0.id }
        guard !changeIDs.isEmpty || !constraintIDs.isEmpty else { return }

        lines.append("")
        lines.append("## When you are done")
        lines.append("Report back by ID:")
        if !changeIDs.isEmpty {
            lines.append("- \(changeIDs.joined(separator: ", ")): what you changed for each, or why you left it unchanged.")
        }
        if !constraintIDs.isEmpty {
            lines.append("- \(constraintIDs.joined(separator: ", ")): confirm each is untouched.")
        }
    }

    // MARK: - Summary (機械可読集計 + 人間向け要約)

    /// confirmed 注釈の type 別件数・priority 別件数・constraint 件数を出力する。
    /// change = !doNotChange、constraint = doNotChange==true で数える（## Changes / ## Do not change と一致）。
    private func appendSummary(project: ProjectDocument, to lines: inout [String]) {
        let confirmed = project.annotations.filter { $0.status == .confirmed }
        let changes     = confirmed.filter { !$0.doNotChange }
        let constraints = confirmed.filter {  $0.doNotChange }

        lines.append("## Summary")

        // 集計行: type 別件数（出現した type のみ rawValue 昇順）
        if changes.isEmpty {
            lines.append("Changes: 0")
        } else {
            // type ごとのカウント
            var typeCounts: [String: Int] = [:]
            for annotation in changes {
                typeCounts[annotation.type.rawValue, default: 0] += 1
            }
            let typeBreakdown = typeCounts.keys.sorted().map { "\($0): \(typeCounts[$0]!)" }.joined(separator: ", ")
            lines.append("Changes: \(changes.count) (\(typeBreakdown))")
        }

        // priority 別件数（high/medium/low の順、0 件は省略）
        let highCount   = changes.filter { $0.priority == .high   }.count
        let mediumCount = changes.filter { $0.priority == .medium }.count
        let lowCount    = changes.filter { $0.priority == .low    }.count
        var priorityParts: [String] = []
        if highCount   > 0 { priorityParts.append("high \(highCount)")   }
        if mediumCount > 0 { priorityParts.append("medium \(mediumCount)") }
        if lowCount    > 0 { priorityParts.append("low \(lowCount)")    }
        if !priorityParts.isEmpty {
            lines.append("Priority: \(priorityParts.joined(separator: ", "))")
        }

        // constraint 件数
        if constraints.count > 0 {
            lines.append("Constraints (do not change): \(constraints.count)")
        }

        // 人間向け平易要約
        if confirmed.isEmpty {
            lines.append("In plain terms: no changes requested yet.")
        } else {
            let kindCount = Set(changes.map { $0.type.rawValue }).count
            var summary = "In plain terms: \(changes.count) change\(changes.count == 1 ? "" : "s") requested"
            if kindCount > 0 {
                summary += " across \(kindCount) kind\(kindCount == 1 ? "" : "s")"
            }
            if constraints.count > 0 {
                summary += ", with \(constraints.count) protected area\(constraints.count == 1 ? "" : "s") that must not change"
            }
            summary += "."
            lines.append(summary)
        }

        lines.append("")
    }

    // MARK: - Global Design Direction (docs/spec/14)

    /// directives を `## Global Design Direction` セクションとして出力する。
    /// 参照スタイルの displayName / character / tokenSignature を併記し、トークン意図・スコープ・
    /// 禁止事項・受入基準まで構造化して LLM に渡す。directives が空なら何も出力しない。
    private func appendDirectives(_ directives: [ProjectDirective], labels: [String: String], to lines: inout [String]) {
        guard !directives.isEmpty else { return }
        lines.append("## Global Design Direction")
        for d in directives {
            lines.append("")
            lines.append("### \(d.id) - \(d.type.displayName)")

            if let ref = d.referenceStyle {
                if let preset = ref.named {
                    lines.append("Reference style: \(preset.displayName) (\(preset.rawValue))")
                    lines.append("Character: \(preset.character)")
                    if !preset.tokenSignature.isEmpty {
                        let sig = preset.tokenSignature.map { "\($0.token)=\($0.value)" }.joined(separator: "; ")
                        lines.append("Style tokens: \(sig)")
                    }
                    if let caution = preset.accessibilityCaution {
                        lines.append("Accessibility note: \(caution)")
                    }
                }
                if let imageId = ref.referenceImageId {
                    lines.append("Reference image: \(imageId)")
                }
                if let note = ref.note, !note.isEmpty {
                    lines.append("Reference note: \(oneLine(note))")
                }
            }

            if !d.tokenIntents.isEmpty {
                lines.append("Token intents:")
                for t in d.tokenIntents {
                    var line = "- \(Self.listItemText(t.token)): \(oneLine(t.direction))"
                    if let target = t.target { line += " -> \(oneLine(target))" }
                    if let scale = t.scale { line += " (\(oneLine(scale)))" }
                    lines.append(line)
                }
            }

            let excludes = d.excludes.map { labels[$0] ?? "\($0) (removed)" }
            lines.append("Applies to: \(scopeDescription(d.appliesTo, excludes: excludes))")
            if let note = d.note, !note.isEmpty {
                lines.append("Note: \(oneLine(note))")
            }

            if !d.doNot.isEmpty {
                lines.append("Do not:")
                for item in d.doNot { lines.append("- \(Self.listItemText(item))") }
            }
            if !d.acceptanceCriteria.isEmpty {
                lines.append("Acceptance:")
                for item in d.acceptanceCriteria { lines.append("- \(Self.listItemText(item))") }
            }
            lines.append("Priority: \(d.priority.rawValue.capitalized)")
        }
        lines.append("")
    }

    private func scopeDescription(_ scope: DirectiveScope, excludes: [String]) -> String {
        var base: String
        switch scope.scope {
        case .wholeImage:
            base = "whole image"
        case .region:
            if let r = scope.regionRect {
                base = "region x=\(px(r.x)), y=\(px(r.y)), w=\(px(r.width)), h=\(px(r.height))"
            } else {
                base = "region"
            }
        case .componentClass:
            base = "component class: \(scope.componentClass.map(oneLine) ?? "unspecified")"
        }
        if !excludes.isEmpty {
            base += " (except \(excludes.joined(separator: ", ")))"
        }
        return base
    }

    // MARK: - Conformance report (Conformance Pass フェーズ6)

    /// `doNotChange=true` 制約注釈のうち verdict=violated のものだけを、表示ラベルの昇順
    /// （= 注釈の配列順）で抽出する（F4: docs/spec/15
    /// 「Violated Constraints セクション」）。制約違反は Conformance Pass 中で最もトラスト影響が
    /// 大きい失敗のため、通常注釈の violated と分離して扱う。
    private func violatedConstraints(project: ProjectDocument) -> [(verdict: ConformanceVerdict, annotation: Annotation)] {
        let annotationsByID = Dictionary(uniqueKeysWithValues: project.annotations.map { ($0.id, $0) })
        let candidates = project.verdicts.filter { verdict in
            verdict.verdict == .violated && annotationsByID[verdict.annotationID]?.doNotChange == true
        }
        let items: [(verdict: ConformanceVerdict, annotation: Annotation)] = candidates.compactMap { verdict in
            guard let annotation = annotationsByID[verdict.annotationID] else { return nil }
            return (verdict, annotation)
        }
        // 見出しは表示ラベル（配列順の連番）なので、内部 ID ではなく配列順で並べる（複製・並べ替えの後も
        // A1, A2 … の順になる。`renderConformance` の注釈別セクションと同じ並び）。
        let order = Dictionary(project.annotations.enumerated().map { ($0.element.id, $0.offset) },
                               uniquingKeysWith: { _, last in last })
        return items.sorted { (order[$0.annotation.id] ?? 0) < (order[$1.annotation.id] ?? 0) }
    }

    /// 採点対象の矩形（Image Coordinate）。`ConformanceEngine.region(for:)` と同じフォールバック
    /// 規則（afterRect → targetRect → beforeRect）を使う（docs/spec/15 §採点対象）。
    private func scoredRegion(_ annotation: Annotation) -> RectValue? {
        annotation.afterRect ?? annotation.targetRect ?? annotation.beforeRect
    }

    /// Violated Constraints セクションを出力する。0 件のときは何も出力しない（空セクションを
    /// 作らない、docs/spec/15）。ヘッダ直下・注釈別詳細セクションより前に呼ぶこと。
    private func appendViolatedConstraints(project: ProjectDocument, to lines: inout [String]) {
        let items = violatedConstraints(project: project)
        guard !items.isEmpty else { return }

        let labels = project.annotationDisplayLabels
        lines.append("## Violated Constraints")
        lines.append("")
        lines.append("`doNotChange=true` regions that changed anyway. Highest-trust-impact failures — review these before any other verdict.")
        lines.append("")
        for (verdict, annotation) in items {
            let label = labels[annotation.id] ?? annotation.id
            let ratioPercent = Int((verdict.changedPixelRatio * 100).rounded())
            lines.append("### \(label)")
            lines.append("- Instruction: \(oneLine(annotation.instruction))")
            lines.append("- Changed pixels: \(ratioPercent)%")
            lines.append("- Source: \(verdict.source.rawValue)")
            if let rect = scoredRegion(annotation) {
                lines.append("- Rect (image px): x=\(px(rect.x)), y=\(px(rect.y)), w=\(px(rect.width)), h=\(px(rect.height))")
            }
            lines.append("")
        }
    }

    /// Conformance Pass の結果を A1/A2 … キーで列挙した conformance.md を生成する。
    /// verdict + source（auto/human）+ 変化比率を明示し、エージェントが
    /// 「修正が満たされたか」を機械的に解釈できる形にする。
    /// verdict が空の場合は呼び出し側が出力をスキップする想定だが、空でも安全なヘッダを返す。
    func renderConformance(project: ProjectDocument) -> String {
        var lines: [String] = []
        lines.append("# Conformance Report")
        lines.append("")
        lines.append("Verdicts for the post-fix verify image, keyed by annotation id.")
        lines.append("")

        if project.verdicts.isEmpty {
            lines.append("_(no verdicts)_")
            return lines.joined(separator: "\n")
        }

        appendViolatedConstraints(project: project, to: &lines)

        // 見出しには表示ラベルを使い、削除済みの参照は `(removed)` で区別する。並び順は表示ラベルの
        // numeric-aware 昇順（文字列順では A10 が A2 より前に来る）。内部 ID の順で並べると、複製・並べ替えの
        // 後に `## A2` が `## A1` より前に出て、ラベル昇順の `patchlens verify` と食い違う（docs/spec/15）。
        let label = project.annotationDisplayLabel(for:)
        let labeledVerdicts = project.verdicts.map { verdict -> ConformanceVerdict in
            var copy = verdict
            copy.annotationID = label(verdict.annotationID)
            return copy
        }
        for verdict in VerifyContract.sortedAscending(labeledVerdicts) {
            let ratioPercent = Int((verdict.changedPixelRatio * 100).rounded())
            lines.append("## \(verdict.annotationID)")
            lines.append("- Verdict: \(verdict.verdict.rawValue)")
            lines.append("- Source: \(verdict.source.rawValue)")
            lines.append("- Changed pixels: \(ratioPercent)%")
            lines.append("")
        }

        // Round history: 収束ループが 1 ラウンド以上進んでいるときだけ出力する（docs/spec/15）。
        // エージェントが「何ラウンドで何件解決し、何が残ったか」を機械的に解釈できる形にする。
        if !project.roundHistory.isEmpty {
            lines.append("## Round History")
            lines.append("")
            // ラウンド番号昇順で安定出力する。
            let rounds = project.roundHistory.sorted { $0.round < $1.round }
            for r in rounds {
                let residuals = r.residualIDs.isEmpty
                    ? "none"
                    : VerifyContract.sortedAnnotationIDs(r.residualIDs).map(label).joined(separator: ", ")
                lines.append("### Round \(r.round)")
                lines.append("- Resolved: \(r.resolvedCount)")
                lines.append("- Residuals: \(residuals)")
                lines.append("")
            }
        }

        return lines.joined(separator: "\n").trimmingCharacters(in: .newlines)
    }
}
