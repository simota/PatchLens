import Foundation

// MARK: - Design Direction (docs/spec/14)
extension ProjectViewModel {
    /// グローバルデザイン指示を設定する。プロジェクトに最大1つ（docs/spec/14）。
    /// 既に存在する場合は何もせず既存 ID を返す。
    @discardableResult
    func addDirective() -> String {
        if let existing = project.directives.first { return existing.id }
        let directive = ProjectDirective(id: nextDirectiveID(), type: .modernize)
        project.directives.append(directive)
        return directive.id
    }

    func deleteDirective(id: String) {
        project.directives.removeAll { $0.id == id }
    }

    func updateDirectiveType(_ type: DirectiveType, for id: String) {
        mutateDirective(id) { $0.type = type }
    }

    func updateDirectivePriority(_ priority: AnnotationPriority, for id: String) {
        mutateDirective(id) { $0.priority = priority }
    }

    /// 参照スタイルのプリセットを設定する。nil で参照スタイルを解除する。
    /// tokenIntents が空のときはプリセットの tokenSignature をプリフィルして編集の土台にする。
    func updateDirectivePreset(_ preset: DesignStylePreset?, for id: String) {
        mutateDirective(id) { directive in
            guard let preset else {
                directive.referenceStyle = nil
                return
            }
            var ref = directive.referenceStyle ?? ReferenceStyle()
            ref.named = preset
            directive.referenceStyle = ref
            if directive.tokenIntents.isEmpty {
                directive.tokenIntents = preset.tokenSignature.map {
                    TokenIntent(token: $0.token, direction: "set", target: $0.value)
                }
            }
        }
    }

    /// プリセットの tokenSignature を明示的に tokenIntents へ流し込む（既存は上書き）。
    func prefillTokenIntentsFromPreset(for id: String) {
        mutateDirective(id) { directive in
            guard let preset = directive.referenceStyle?.named else { return }
            directive.tokenIntents = preset.tokenSignature.map {
                TokenIntent(token: $0.token, direction: "set", target: $0.value)
            }
        }
    }

    func setTokenIntents(_ intents: [TokenIntent], for id: String) {
        mutateDirective(id) { $0.tokenIntents = intents }
    }

    func addTokenIntent(for id: String) {
        mutateDirective(id) { $0.tokenIntents.append(TokenIntent(token: "", direction: "set")) }
    }

    func removeTokenIntent(at index: Int, for id: String) {
        mutateDirective(id) { directive in
            guard directive.tokenIntents.indices.contains(index) else { return }
            directive.tokenIntents.remove(at: index)
        }
    }

    func updateDirectiveExcludes(_ excludes: [String], for id: String) {
        mutateDirective(id) { $0.excludes = excludes }
    }

    func updateDirectiveDoNot(_ doNot: [String], for id: String) {
        mutateDirective(id) { $0.doNot = doNot }
    }

    func updateDirectiveAcceptance(_ criteria: [String], for id: String) {
        mutateDirective(id) { $0.acceptanceCriteria = criteria }
    }

    func updateDirectiveNote(_ note: String?, for id: String) {
        mutateDirective(id) { directive in
            let trimmed = note?.trimmingCharacters(in: .whitespacesAndNewlines)
            directive.note = (trimmed?.isEmpty ?? true) ? nil : trimmed
        }
    }

    private func mutateDirective(_ id: String, _ transform: (inout ProjectDirective) -> Void) {
        guard let index = project.directives.firstIndex(where: { $0.id == id }) else { return }
        transform(&project.directives[index])
    }
}
