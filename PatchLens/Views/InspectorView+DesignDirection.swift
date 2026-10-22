import SwiftUI

// MARK: - Design Direction (docs/spec/14)
extension InspectorView {
    @ViewBuilder
    var directiveSectionBody: some View {
        if let directive = viewModel.project.directives.first {
            // 最大1つ。複数化は許可しない（複数の参照スタイル＝矛盾シグナル）。
            directiveRows(for: directive)
        } else {
            Label("Choose a reference style and describe the design values to change across the whole screen.", systemImage: "wand.and.stars")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Button("Set design direction") {
                viewModel.addDirective()
            }
        }
    }

    @ViewBuilder
    private func directiveRows(for directive: ProjectDirective) -> some View {
        let current = currentDirective(for: directive.id) ?? directive

        HStack {
            Label(directive.id, systemImage: "paintpalette")
                .font(.system(.subheadline, design: .monospaced))
            Spacer()
            Button(role: .destructive) {
                viewModel.deleteDirective(id: directive.id)
            } label: {
                Image(systemName: "trash")
            }
            .buttonStyle(.borderless)
            .help("Delete \(directive.id)")
            .accessibilityLabel("Delete \(directive.id)")
        }

        Picker("Type", selection: directiveTypeBinding(for: directive)) {
            ForEach(DirectiveType.allCases, id: \.self) { type in
                Text(type.rawValue.capitalized).tag(type)
            }
        }

        Picker("Reference style", selection: directivePresetBinding(for: directive)) {
            Text("None").tag(Optional<DesignStylePreset>.none)
            ForEach(DesignStylePreset.allCases, id: \.self) { preset in
                Text(preset.displayName).tag(Optional(preset))
            }
        }

        // 選択中プリセットのキャラクター / トークン署名 / a11y 注意をライブプレビュー（出力と同内容）。
        if let preset = current.referenceStyle?.named {
            Text(preset.character)
                .font(.caption)
                .foregroundStyle(.secondary)
            if !preset.tokenSignature.isEmpty {
                let sig = preset.tokenSignature.map { "\($0.token)=\($0.value)" }.joined(separator: "; ")
                Text("Tokens: \(sig)")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
            if let caution = preset.accessibilityCaution {
                Label(caution, systemImage: "exclamationmark.triangle")
                    .font(.caption2)
                    .foregroundStyle(.primary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }

        Picker("Priority", selection: directivePriorityBinding(for: directive)) {
            ForEach(AnnotationPriority.allCases, id: \.self) { priority in
                Text(priority.rawValue.capitalized).tag(priority)
            }
        }

        // Token intents（編集可能）。
        ForEach(Array(current.tokenIntents.enumerated()), id: \.offset) { index, _ in
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text("Token \(index + 1)")
                        .font(.subheadline.weight(.medium))
                    Spacer()
                    Button(role: .destructive) {
                        viewModel.removeTokenIntent(at: index, for: directive.id)
                    } label: {
                        Image(systemName: "minus.circle")
                    }
                    .buttonStyle(.borderless)
                    .help("Remove token intent")
                    .accessibilityLabel("Remove token intent \(index + 1)")
                }
                IMEStableTextField("Token", text: tokenIntentFieldBinding(directive: directive, index: index, field: .token))
                    .accessibilityLabel("Token name \(index + 1)")
                IMEStableTextField("Direction", text: tokenIntentFieldBinding(directive: directive, index: index, field: .direction))
                    .accessibilityLabel("Token direction \(index + 1)")
                IMEStableTextField("Target (optional)", text: tokenIntentFieldBinding(directive: directive, index: index, field: .target))
                    .accessibilityLabel("Token target \(index + 1), optional")
            }
            .padding(.vertical, 4)
            // 識別子が位置（offset）ベースのため、行削除時にフォーカス中のフィールドが別 index へ
            // 再バインドされ、IMEStableTextField の保持テキストが別 intent に書き込まれてしまう。
            // 件数を識別子に含めて削除時に全行を再生成し、stale な再バインドを防ぐ
            // （フォーカスは落ちるが、別 intent を上書きするより安全）。
            .id("tokenIntent-\(index)-of-\(current.tokenIntents.count)")
        }
        VStack(alignment: .leading, spacing: 8) {
            Button {
                viewModel.addTokenIntent(for: directive.id)
            } label: {
                Label("Add token", systemImage: "plus")
            }
            .buttonStyle(.borderless)
            if current.referenceStyle?.named != nil {
                Button("Use preset tokens") { viewModel.prefillTokenIntentsFromPreset(for: directive.id) }
                    .buttonStyle(.borderless)
                    .foregroundStyle(.secondary)
            }
        }

        IMEStableTextField("Excludes", text: directiveExcludesBinding(for: directive))
            .help("Annotation labels separated by commas, such as A1, A2.")
            // 削除・並べ替えで表示番号が変わった場合は、古い番号の入力バッファも破棄する。
            .id(viewModel.project.annotations.map(\.id))
        VStack(alignment: .leading, spacing: 6) {
            Text("Do not change")
                .font(.subheadline.weight(.medium))
            IMEStableTextField("One constraint per line", text: directiveDoNotBinding(for: directive), axis: .vertical, lineLimit: 1...4)
                .labelsHidden()
                .textFieldStyle(.roundedBorder)
                .accessibilityLabel("Do not change, one constraint per line")
        }
        VStack(alignment: .leading, spacing: 6) {
            Text("Acceptance criteria")
                .font(.subheadline.weight(.medium))
            IMEStableTextField("One criterion per line", text: directiveAcceptanceBinding(for: directive), axis: .vertical, lineLimit: 1...4)
                .labelsHidden()
                .textFieldStyle(.roundedBorder)
                .accessibilityLabel("Acceptance criteria, one per line")
        }
        IMEStableTextField("Note", text: directiveNoteBinding(for: directive))

        // 曖昧さ診断（docs/spec/14）: 参照スタイルも token intents も無いと出力で弾かれる。
        if current.referenceStyle?.named == nil
            && current.referenceStyle?.referenceImageId == nil
            && current.tokenIntents.isEmpty {
            Label("Choose a reference style or add design values before export.", systemImage: "exclamationmark.circle")
                .font(.caption)
                .foregroundStyle(.primary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private enum TokenIntentField { case token, direction, target }

    private func tokenIntentFieldBinding(directive: ProjectDirective, index: Int, field: TokenIntentField) -> Binding<String> {
        Binding {
            guard let intents = currentDirective(for: directive.id)?.tokenIntents,
                  intents.indices.contains(index) else { return "" }
            switch field {
            case .token:     return intents[index].token
            case .direction: return intents[index].direction
            case .target:    return intents[index].target ?? ""
            }
        } set: { value in
            guard var intents = currentDirective(for: directive.id)?.tokenIntents,
                  intents.indices.contains(index) else { return }
            switch field {
            case .token:     intents[index].token = value
            case .direction: intents[index].direction = value
            case .target:    intents[index].target = value.isEmpty ? nil : value
            }
            viewModel.setTokenIntents(intents, for: directive.id)
        }
    }

    private func directiveTypeBinding(for directive: ProjectDirective) -> Binding<DirectiveType> {
        Binding {
            currentDirective(for: directive.id)?.type ?? directive.type
        } set: { viewModel.updateDirectiveType($0, for: directive.id) }
    }

    private func directivePresetBinding(for directive: ProjectDirective) -> Binding<DesignStylePreset?> {
        Binding {
            currentDirective(for: directive.id)?.referenceStyle?.named
        } set: { viewModel.updateDirectivePreset($0, for: directive.id) }
    }

    private func directivePriorityBinding(for directive: ProjectDirective) -> Binding<AnnotationPriority> {
        Binding {
            currentDirective(for: directive.id)?.priority ?? directive.priority
        } set: { viewModel.updateDirectivePriority($0, for: directive.id) }
    }

    private func directiveExcludesBinding(for directive: ProjectDirective) -> Binding<String> {
        Binding {
            (currentDirective(for: directive.id)?.excludes ?? [])
                .map { viewModel.project.annotationDisplayLabel(for: $0) }
                .joined(separator: ", ")
        } set: { value in
            guard let list = DirectiveExclusionLabels.annotationIDs(from: value, in: viewModel.project) else {
                return
            }
            viewModel.updateDirectiveExcludes(list, for: directive.id)
        }
    }

    private func directiveDoNotBinding(for directive: ProjectDirective) -> Binding<String> {
        Binding {
            (currentDirective(for: directive.id)?.doNot ?? []).joined(separator: "\n")
        } set: { value in
            viewModel.updateDirectiveDoNot(splitLines(value), for: directive.id)
        }
    }

    private func directiveAcceptanceBinding(for directive: ProjectDirective) -> Binding<String> {
        Binding {
            (currentDirective(for: directive.id)?.acceptanceCriteria ?? []).joined(separator: "\n")
        } set: { value in
            viewModel.updateDirectiveAcceptance(splitLines(value), for: directive.id)
        }
    }

    private func directiveNoteBinding(for directive: ProjectDirective) -> Binding<String> {
        Binding {
            currentDirective(for: directive.id)?.note ?? ""
        } set: { viewModel.updateDirectiveNote($0, for: directive.id) }
    }

    private func splitLines(_ value: String) -> [String] {
        // "\r\n" は Swift では 1 文字のため "\n" で split しても分かれない。貼り付けた CRLF や
        // U+2028 も行区切りとして扱い、1 項目に改行を残さない。
        value.components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
    }

    private func currentDirective(for id: String) -> ProjectDirective? {
        viewModel.project.directives.first { $0.id == id }
    }
}

enum DirectiveExclusionLabels {
    /// キャンバスと同じ表示番号を永続的な内部 ID へ戻す。入力途中や不明な番号を
    /// 内部 ID として保存すると別注釈に偶然一致し得るため、全件を解決できるまで更新しない。
    static func annotationIDs(from value: String, in project: ProjectDocument) -> [Annotation.ID]? {
        let labels = value.split(whereSeparator: { $0 == "," || $0 == "\n" })
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
        let idsByLabel = Dictionary(uniqueKeysWithValues: project.annotationDisplayLabels.map { ($0.value, $0.key) })
        var ids: [Annotation.ID] = []
        for label in labels {
            guard let id = idsByLabel[label] else { return nil }
            if !ids.contains(id) { ids.append(id) }
        }
        return ids
    }
}
