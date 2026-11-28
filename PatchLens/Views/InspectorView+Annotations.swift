import AppKit
import SwiftUI

// MARK: - Annotation rows (Move / Numeric Delta含む)
extension InspectorView {
    @ViewBuilder
    func rows(for annotation: Annotation) -> some View {
        let current = currentAnnotation(for: annotation.id) ?? annotation
        // macOS では TextField(axis:.vertical) の Return は改行ではなく確定になり改行入力できない。
        // 複数行の修正指示（Enter で改行）を書けるよう TextEditor を使う。TextEditor は
        // プレースホルダを持たないため、空のとき placeholderText を非操作オーバーレイで重ねる。
        let instruction = instructionBinding(for: annotation)
        // 実装契約の両半分（変更 / 変更禁止）を、描いた直後の最初の判断として示す。
        Picker("Intent", selection: doNotChangeBinding(for: annotation)) {
            Text("Change").tag(false)
            Label("Do Not Change", systemImage: "lock.fill").tag(true)
        }
        .pickerStyle(.segmented)
        .labelsHidden()
        .accessibilityLabel("Change or Do Not Change")
        .accessibilityIdentifier("annotation-intent-picker")

        // R-5: 変更禁止のときだけ、なぜ触らないかの構造化理由を選ばせる。
        if current.doNotChange {
            Picker("Reason", selection: constraintReasonBinding(for: annotation)) {
                ForEach(ConstraintReason.allCases, id: \.self) { reason in
                    Text(reason.displayName).tag(reason)
                }
            }
            Text("Do Not Change keeps this region out of the agent's edits.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }

        VStack(alignment: .leading, spacing: 6) {
            Text(annotation.shape == .text ? "Label text" : "Instruction")
                .font(.subheadline.weight(.medium))
            ZStack(alignment: .topLeading) {
                IMEStableTextEditor(
                    text: instruction,
                    requestFocus: viewModel.requestedInstructionFocusID == annotation.id,
                    onFocusConsumed: { viewModel.requestedInstructionFocusID = nil }
                )
                    .font(.body)
                    .scrollContentBackground(.hidden)
                    .frame(minHeight: 96, maxHeight: 180)
                    .accessibilityLabel(annotation.shape == .text ? "Label text" : "Change instruction")
                    .accessibilityIdentifier("annotation-instruction-editor")

                if instruction.wrappedValue.isEmpty {
                    Text(placeholderText(for: annotation))
                        .font(.body)
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 8)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                }
            }
            .padding(4)
            .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 6))
            .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(.secondary.opacity(0.3)))
        }

        // 構造化項目（Do Not Change・文言・数値デルタ・移動先・振る舞い）から指示文を下書きする。
        // 指示文が空のときだけ、文を先に見せ、押したときだけ書き込む（手入力と同じ規則。
        // docs/spec/07「指示文の下書き」）。入力済みの文は上書きを勧めない。
        if annotation.shape != .text,
           instruction.wrappedValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
           let draft = viewModel.instructionDraft(for: annotation.id) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Draft: \(draft)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("annotation-instruction-draft")
                Button("Use Draft") {
                    // 入力中の欄の古い全文が後から書き戻されないよう、先に確定する。
                    NSApp.keyWindow?.makeFirstResponder(nil)
                    viewModel.applyInstructionDraft(for: annotation.id)
                }
                .controlSize(.small)
                .help("Write this sentence, made from the details below, into the instruction. ⌘Z undoes it.")
                .accessibilityIdentifier("annotation-use-draft-button")
            }
        }

        // 案B: confirmed 注釈の instruction が空白のみのとき警告を表示する。
        // ReadabilityDiagnostics の empty-instruction 判定（status == .confirmed && trimmed.isEmpty）と整合。
        if current.status == .confirmed
            && current.instruction.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            Label("Add an instruction before export.", systemImage: "exclamationmark.circle")
                .font(.caption)
                .foregroundStyle(.primary)
                .fixedSize(horizontal: false, vertical: true)
        }

        Picker("Status", selection: statusBinding(for: annotation)) {
            ForEach(AnnotationStatus.allCases, id: \.self) { status in
                Label(status.displayName, systemImage: status.systemImage).tag(status)
            }
        }

        if current.status == .ignored {
            IMEStableTextField("Exclusion reason", text: exclusionReasonBinding(for: annotation), axis: .vertical, lineLimit: 1...3)
                .accessibilityIdentifier("annotation-exclusion-reason")
            if current.exclusionReason?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true {
                Label("Add an exclusion reason before export.", systemImage: "exclamationmark.circle")
                    .font(.caption)
                    .foregroundStyle(.primary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }

        DisclosureGroup {
            Picker("Type", selection: typeBinding(for: annotation)) {
                ForEach(AnnotationType.allCases, id: \.self) { type in
                    Text(type.rawValue.capitalized).tag(type)
                }
            }

            Picker("Priority", selection: priorityBinding(for: annotation)) {
                ForEach(AnnotationPriority.allCases, id: \.self) { priority in
                    Text(priority.rawValue.capitalized).tag(priority)
                }
            }

            // before / after は copy・replace で必須相当、layout・style で推奨（docs/spec/07 の type 表）。
            // 他の type でも値が残っていれば出力されるため、見えない値を書き出さないよう表示して編集・消去できるようにする。
            if ([.copy, .replace, .layout, .style] as [AnnotationType]).contains(current.type) || current.before != nil || current.after != nil {
                copyTextRows(for: annotation, isRequired: current.type == .copy || current.type == .replace)
            }
            if current.type == .behavior {
                behaviorSpecRows(for: annotation)
            }

            visibleTextRows(for: annotation)

            codeHintRows(for: annotation)

            if annotation.type == .move {
                moveDestinationRows(for: annotation)
            }

            rectRows(for: annotation)

            numericDeltaRows(for: annotation)

            // variants モード専用: variantRects 一覧と版別指示文オーバーライド。
            if viewModel.editorMode == .variants {
                variantRectsRows(for: annotation)
            }
        } label: {
            VStack(alignment: .leading, spacing: 3) {
                Text("Details")
                if let summary = detailsSummary(for: current) {
                    Text(summary)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .id(annotation.id)
    }

    private func detailsSummary(for annotation: Annotation) -> String? {
        var parts: [String] = []
        if annotation.doNotChange { parts.append("Do Not Change") }
        if annotation.destinationRect != nil || annotation.destinationAnchor != nil || annotation.moveDelta != nil {
            parts.append("Move set")
        }
        if annotation.numericDelta != nil { parts.append("Value set") }
        if viewModel.editorMode == .variants, let count = annotation.variantRects?.count, count > 0 {
            parts.append("\(count) panels")
        }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    /// move 注釈の移動先サマリー（読み取り専用）と解除ボタン（docs/spec/07）。
    @ViewBuilder
    private func moveDestinationRows(for annotation: Annotation) -> some View {
        let current = currentAnnotation(for: annotation.id) ?? annotation
        if let dest = current.destinationRect {
            Text("Move to: x=\(Int(dest.x)), y=\(Int(dest.y)), w=\(Int(dest.width)), h=\(Int(dest.height))")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        if let anchor = current.destinationAnchor {
            Text("Move to: \(anchor.relativeTo) (\(anchor.placement.rawValue))")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        if let delta = current.moveDelta {
            Text("Delta: dx=\(Int(delta.dx)), dy=\(Int(delta.dy))")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        if current.destinationRect == nil && current.destinationAnchor == nil {
            Label("Set a destination from the canvas to show the move arrow.", systemImage: "arrow.up.right")
                .font(.caption)
                .foregroundStyle(.secondary)
        } else {
            Button("Clear destination") {
                viewModel.clearMoveDestination(for: annotation.id)
            }
            .buttonStyle(.borderless)
        }
    }

    /// 変更前後テキスト。copy / replace では少なくとも一方が必要（type-required-field）。
    @ViewBuilder
    private func copyTextRows(for annotation: Annotation, isRequired: Bool) -> some View {
        IMEStableTextField("Before text", text: Binding {
            currentAnnotation(for: annotation.id)?.before ?? ""
        } set: { value in
            viewModel.updateBeforeText(value, for: annotation.id)
        }, axis: .vertical, lineLimit: 1...3)
        .accessibilityIdentifier("annotation-before-text")
        IMEStableTextField("After text", text: Binding {
            currentAnnotation(for: annotation.id)?.after ?? ""
        } set: { value in
            viewModel.updateAfterText(value, for: annotation.id)
        }, axis: .vertical, lineLimit: 1...3)
        .accessibilityIdentifier("annotation-after-text")
        Text(isRequired ? "Add at least one. The agent receives this text as written." : "Optional. The agent receives this text as written.")
            .font(.caption)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
    }

    /// 領域内に表示されている文字（1 行 = 1 要素）。エージェントがソースコードを検索して対象を見つける手がかり。
    /// 「Read from Image」は端末内で読み取り、マスクした部分の文字は使わない（docs/spec/07）。
    @ViewBuilder
    private func visibleTextRows(for annotation: Annotation) -> some View {
        let isReading = viewModel.readingVisibleTextIDs.contains(annotation.id)
        IMEStableTextField("Visible text (one per line)", text: Binding {
            VisibleText.editorText(currentAnnotation(for: annotation.id)?.visibleText)
        } set: { value in
            viewModel.updateVisibleText(editorText: value, for: annotation.id)
        }, axis: .vertical, lineLimit: 1...4)
        .accessibilityIdentifier("annotation-visible-text")
        HStack(spacing: 8) {
            Button {
                // 入力中の欄を確定してから読む。IMEStableTextField はフォーカス中に上流の変更を取り込まず、
                // 次のキー入力で古い全文を書き戻して読み取り結果を打ち消すため。
                NSApp.keyWindow?.makeFirstResponder(nil)
                Task { await viewModel.readVisibleText(for: [annotation.id]) }
            } label: {
                Label(isReading ? "Reading…" : "Read from Image", systemImage: "text.viewfinder")
            }
            .disabled(isReading || !viewModel.canReadVisibleText(for: annotation.id))
            .help(viewModel.canReadVisibleText(for: annotation.id)
                  ? "Read the text inside this area on this Mac. Masked areas are never read."
                  : "Draw this change's area on a loaded image to read its text.")
            .accessibilityIdentifier("annotation-read-visible-text")
            if isReading {
                ProgressView().controlSize(.small)
            }
        }
        if let message = viewModel.visibleTextMessage {
            Label(message, systemImage: "info.circle")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        Text("Exact text shown in this area. Agents use it to find the element in code; it is not an instruction.")
            .font(.caption)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
    }

    /// コード上の手がかり（1 行 = 1 件、`file:` / `component:` / `selector:` / `route:` を前置）。
    /// 種類を省いた行は推定し、欄を離れると `種類: 値` の形で表示し直す（docs/spec/07）。
    @ViewBuilder
    private func codeHintRows(for annotation: Annotation) -> some View {
        IMEStableTextField("Code hints (one per line)", text: Binding {
            CodeHints.editorText(currentAnnotation(for: annotation.id)?.codeHints)
        } set: { value in
            viewModel.updateCodeHints(editorText: value, for: annotation.id)
        }, axis: .vertical, lineLimit: 1...4)
        .accessibilityIdentifier("annotation-code-hints")
        Text("Where this element lives in code, if you know: file: src/LoginForm.tsx, component: LoginForm, selector: .btn-primary, route: /login. Agents use it to find the element; it is not an instruction.")
            .font(.caption)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
    }

    /// behavior の trigger / condition / action。action が空のままでは type-required-field が残る。
    @ViewBuilder
    private func behaviorSpecRows(for annotation: Annotation) -> some View {
        let spec = currentAnnotation(for: annotation.id)?.behaviorSpec
        Picker("Trigger", selection: Binding {
            currentAnnotation(for: annotation.id)?.behaviorSpec?.trigger ?? .click
        } set: { trigger in
            var next = currentAnnotation(for: annotation.id)?.behaviorSpec ?? BehaviorSpec(trigger: trigger, condition: nil, action: "")
            next.trigger = trigger
            viewModel.updateBehaviorSpec(next, for: annotation.id)
        }) {
            ForEach(BehaviorSpec.Trigger.allCases, id: \.self) { trigger in
                Text(trigger.rawValue.capitalized).tag(trigger)
            }
        }
        IMEStableTextField("Condition (optional)", text: Binding {
            currentAnnotation(for: annotation.id)?.behaviorSpec?.condition ?? ""
        } set: { value in
            var next = currentAnnotation(for: annotation.id)?.behaviorSpec ?? BehaviorSpec(trigger: .click, condition: nil, action: "")
            next.condition = value.isEmpty ? nil : value
            viewModel.updateBehaviorSpec(next, for: annotation.id)
        })
        IMEStableTextField("Action", text: Binding {
            currentAnnotation(for: annotation.id)?.behaviorSpec?.action ?? ""
        } set: { value in
            var next = currentAnnotation(for: annotation.id)?.behaviorSpec ?? BehaviorSpec(trigger: .click, condition: nil, action: "")
            next.action = value
            viewModel.updateBehaviorSpec(next, for: annotation.id)
        }, axis: .vertical, lineLimit: 1...3)
        .accessibilityIdentifier("annotation-behavior-action")
        if spec != nil {
            Button("Clear behavior") {
                viewModel.updateBehaviorSpec(nil, for: annotation.id)
            }
            .buttonStyle(.borderless)
            .foregroundStyle(.secondary)
        }
    }

    /// 矩形の位置とサイズを画像座標（px）で指定する。ドラッグできない利用者の代替手段（WCAG 2.1.1）。
    @ViewBuilder
    private func rectRows(for annotation: Annotation) -> some View {
        let current = currentAnnotation(for: annotation.id) ?? annotation
        if current.shape == .rect {
            let roles: [(title: String, role: AnnotationRectRole)] = [
                ("Target Rect (px)", .target), ("Before Rect (px)", .before), ("After Rect (px)", .after)
            ].filter { viewModel.rect(of: current, for: $0.role) != nil }
            ForEach(roles, id: \.title) { item in
                VStack(alignment: .leading, spacing: 4) {
                    Text(item.title)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    HStack(spacing: 6) {
                        rectField("x", \.x, title: item.title, role: item.role, id: annotation.id)
                        rectField("y", \.y, title: item.title, role: item.role, id: annotation.id)
                        rectField("w", \.width, title: item.title, role: item.role, id: annotation.id)
                        rectField("h", \.height, title: item.title, role: item.role, id: annotation.id)
                    }
                }
            }
        }
    }

    func rectField(
        _ label: String,
        _ keyPath: WritableKeyPath<RectValue, CGFloat>,
        title: String,
        role: AnnotationRectRole,
        id: Annotation.ID
    ) -> some View {
        HStack(spacing: 2) {
            Text(label)
                .font(.caption.monospaced())
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
            TextField(label, value: Binding<Double> {
                guard let annotation = currentAnnotation(for: id),
                      let rect = viewModel.rect(of: annotation, for: role) else { return 0 }
                return Double(rect[keyPath: keyPath])
            } set: { value in
                guard let annotation = currentAnnotation(for: id),
                      var rect = viewModel.rect(of: annotation, for: role) else { return }
                rect[keyPath: keyPath] = CGFloat(value)
                viewModel.setAnnotationRect(rect, for: role, id: id)
            }, format: .number.precision(.fractionLength(0...1)))
            .labelsHidden()
            .monospacedDigit()
            .accessibilityLabel("\(title.replacingOccurrences(of: " (px)", with: "")) \(["w": "width", "h": "height"][label] ?? label), pixels")
        }
    }

    /// 数値デルタの編集行。property/beforeValue/afterValue/unit の入力欄を提供する。
    /// numericDelta が nil のときは空欄が表示され、property に入力すると自動で初期化する。
    @ViewBuilder
    private func numericDeltaRows(for annotation: Annotation) -> some View {
        let current = currentAnnotation(for: annotation.id) ?? annotation
        let hasDelta = current.numericDelta != nil

        IMEStableTextField("Numeric property", text: numericDeltaPropertyBinding(for: annotation))
            .help("Enter the property to compare, such as padding, width, or font size.")

        if hasDelta {
            TextField("Before", value: numericDeltaBeforeBinding(for: annotation), format: .number)
                .monospacedDigit()
            TextField("After", value: numericDeltaAfterBinding(for: annotation), format: .number)
                .monospacedDigit()
            IMEStableTextField("Unit", text: numericDeltaUnitBinding(for: annotation))

            Button("Clear numeric delta") {
                viewModel.updateNumericDelta(nil, for: annotation.id)
            }
            .buttonStyle(.borderless)
            .foregroundStyle(.secondary)
        }
    }

    private func numericDeltaPropertyBinding(for annotation: Annotation) -> Binding<String> {
        Binding {
            currentAnnotation(for: annotation.id)?.numericDelta?.property ?? ""
        } set: { value in
            let current = currentAnnotation(for: annotation.id) ?? annotation
            if value.isEmpty {
                viewModel.updateNumericDelta(nil, for: annotation.id)
            } else {
                let existing = current.numericDelta
                viewModel.updateNumericDelta(
                    NumericDelta(
                        property: value,
                        beforeValue: existing?.beforeValue ?? 0,
                        afterValue: existing?.afterValue ?? 0,
                        unit: existing?.unit ?? ""
                    ),
                    for: annotation.id
                )
            }
        }
    }

    private func numericDeltaBeforeBinding(for annotation: Annotation) -> Binding<Double> {
        Binding {
            currentAnnotation(for: annotation.id)?.numericDelta?.beforeValue ?? 0
        } set: { value in
            let current = currentAnnotation(for: annotation.id) ?? annotation
            guard let existing = current.numericDelta else { return }
            viewModel.updateNumericDelta(
                NumericDelta(property: existing.property, beforeValue: value, afterValue: existing.afterValue, unit: existing.unit),
                for: annotation.id
            )
        }
    }

    private func numericDeltaAfterBinding(for annotation: Annotation) -> Binding<Double> {
        Binding {
            currentAnnotation(for: annotation.id)?.numericDelta?.afterValue ?? 0
        } set: { value in
            let current = currentAnnotation(for: annotation.id) ?? annotation
            guard let existing = current.numericDelta else { return }
            viewModel.updateNumericDelta(
                NumericDelta(property: existing.property, beforeValue: existing.beforeValue, afterValue: value, unit: existing.unit),
                for: annotation.id
            )
        }
    }

    private func numericDeltaUnitBinding(for annotation: Annotation) -> Binding<String> {
        Binding {
            currentAnnotation(for: annotation.id)?.numericDelta?.unit ?? ""
        } set: { value in
            let current = currentAnnotation(for: annotation.id) ?? annotation
            guard let existing = current.numericDelta else { return }
            viewModel.updateNumericDelta(
                NumericDelta(property: existing.property, beforeValue: existing.beforeValue, afterValue: existing.afterValue, unit: value),
                for: annotation.id
            )
        }
    }

    private func instructionBinding(for annotation: Annotation) -> Binding<String> {
        Binding {
            currentAnnotation(for: annotation.id)?.instruction ?? annotation.instruction
        } set: { instruction in
            viewModel.updateInstruction(instruction, for: annotation.id)
        }
    }

    private func typeBinding(for annotation: Annotation) -> Binding<AnnotationType> {
        Binding {
            currentAnnotation(for: annotation.id)?.type ?? annotation.type
        } set: { type in
            let priority = currentAnnotation(for: annotation.id)?.priority ?? annotation.priority
            viewModel.updateAnnotation(id: annotation.id, type: type, priority: priority)
        }
    }

    private func priorityBinding(for annotation: Annotation) -> Binding<AnnotationPriority> {
        Binding {
            currentAnnotation(for: annotation.id)?.priority ?? annotation.priority
        } set: { priority in
            let type = currentAnnotation(for: annotation.id)?.type ?? annotation.type
            viewModel.updateAnnotation(id: annotation.id, type: type, priority: priority)
        }
    }

    private func statusBinding(for annotation: Annotation) -> Binding<AnnotationStatus> {
        Binding {
            currentAnnotation(for: annotation.id)?.status ?? annotation.status
        } set: { status in
            viewModel.updateAnnotationStatus(status, for: annotation.id)
        }
    }

    private func exclusionReasonBinding(for annotation: Annotation) -> Binding<String> {
        Binding {
            currentAnnotation(for: annotation.id)?.exclusionReason ?? ""
        } set: { reason in
            viewModel.updateExclusionReason(reason, for: annotation.id)
        }
    }

    /// 構造化理由の選択。未設定（nil）は既定 `.other` を表示する（Picker は非 Optional 値を要求するため）。
    private func constraintReasonBinding(for annotation: Annotation) -> Binding<ConstraintReason> {
        Binding {
            currentAnnotation(for: annotation.id)?.constraintReason ?? annotation.constraintReason ?? .other
        } set: { reason in
            viewModel.updateConstraintReason(reason, for: annotation.id)
        }
    }

    private func doNotChangeBinding(for annotation: Annotation) -> Binding<Bool> {
        Binding {
            currentAnnotation(for: annotation.id)?.doNotChange ?? annotation.doNotChange
        } set: { value in
            viewModel.updateDoNotChange(value, for: annotation.id)
        }
    }

    // 案A: AnnotationType 別プレースホルダ。shape == .text はラベル注釈なので従来通り "Label text" を優先する。
    // 各例文は LLM 向け命令形（動詞+対象+数値/単位）の手本。
    private func placeholderText(for annotation: Annotation) -> String {
        if annotation.shape == .text { return "Label text" }
        let current = currentAnnotation(for: annotation.id) ?? annotation
        switch current.type {
        case .layout:     return "e.g. Align the form fields to an 8pt baseline grid"
        case .spacing:    return "e.g. Increase the gap between cards to 24px"
        case .copy:       return "e.g. Change the label to \"Sign up free\""
        case .style:      return "e.g. Use brand primary #0057FF for the CTA"
        case .move:       return "e.g. Move the button 24px below the header"
        case .resize:     return "e.g. Make the banner full-width on mobile"
        case .add:        return "e.g. Add a centered loading spinner"
        case .remove:     return "e.g. Remove the redundant Cancel link"
        case .replace:    return "e.g. Replace the icon with its outlined variant"
        case .constraint: return "e.g. Keep the logo and its spacing unchanged"
        case .behavior:   return "e.g. Disable Submit until all required fields are valid"
        case .note:       return "e.g. This area needs an accessibility review"
        }
    }
}
