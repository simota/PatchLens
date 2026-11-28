import Foundation

/// 指示文の下書き（docs/spec/07「指示文の下書き」）。構造化項目から作った文を、単体では
/// 入力と同じ規則で、一括では空の指示文だけに書き込む。どちらも 1 つの Undo ステップ。
extension ProjectViewModel {
    /// 移動量の単位に使う倍率。主画像（source）の倍率、無ければ全画像で同じ倍率のときだけその値。
    var instructionDraftScale: Double? {
        if let source = project.images.first(where: { $0.role == .source }) { return source.scale }
        let scales = Set(project.images.map(\.scale))
        return scales.count == 1 ? scales.first : nil
    }

    /// Inspector の Draft from Details に出す文。作れない、または現在の指示文と同じなら nil。
    func instructionDraft(for id: Annotation.ID) -> String? {
        guard let annotation = project.annotations.first(where: { $0.id == id }),
              let draft = InstructionDraft.draft(for: annotation, scale: instructionDraftScale),
              draft != annotation.instruction.trimmingCharacters(in: .whitespacesAndNewlines)
        else { return nil }
        return draft
    }

    /// 単体の下書きを指示文へ書き込む。手入力と同じ `updateInstruction` を通すため、
    /// 空でない指示文になった注釈は手入力と同じく Included になる（利用者が文を見て選んだ操作）。
    /// - Returns: 書き込んだか。
    @discardableResult
    func applyInstructionDraft(for id: Annotation.ID) -> Bool {
        guard let draft = instructionDraft(for: id) else { return false }
        commitUndoCheckpoint()
        updateInstruction(draft, for: id)
        commitUndoCheckpoint()
        return true
    }

    /// 一括の下書きの対象: 選択中（無ければ全件）のうち、指示文が空で下書きを作れる注釈（配列順）。
    var missingInstructionDraftTargets: [Annotation.ID] {
        let scope = selectedAnnotationIDsInOrder.isEmpty
            ? project.annotations.map(\.id)
            : selectedAnnotationIDsInOrder
        let ids = Set(scope)
        let scale = instructionDraftScale
        return project.annotations
            .filter { ids.contains($0.id) && InstructionDraft.canFillEmptyInstruction($0, scale: scale) }
            .map(\.id)
    }

    /// 空の指示文を下書きで埋める。状態は変えない: Needs work の注釈は Needs work のまま残り、
    /// Export の readiness gate で 1 件ずつ確認を求める（一括で書いた文を確認済みとして扱わない）。
    /// - Returns: 書き込んだ件数。
    @discardableResult
    func draftMissingInstructions() -> Int {
        let targets = missingInstructionDraftTargets
        guard !targets.isEmpty else { return 0 }
        commitUndoCheckpoint()
        let scale = instructionDraftScale
        var count = 0
        for id in targets {
            guard let index = project.annotations.firstIndex(where: { $0.id == id }),
                  let draft = InstructionDraft.draft(for: project.annotations[index], scale: scale)
            else { continue }
            project.annotations[index].instruction = draft
            count += 1
        }
        commitUndoCheckpoint()
        let needsWork = targets.filter { id in
            project.annotations.first(where: { $0.id == id })?.status == .candidate
        }.count
        lastInstructionDraftMessage = Self.instructionDraftMessage(drafted: count, needsWork: needsWork)
        return count
    }

    /// 一括の下書きの結果の文。確認が残る件数を添え、次の操作（確認して Included にする）を示す。
    nonisolated static func instructionDraftMessage(drafted: Int, needsWork: Int) -> String {
        let noun = drafted == 1 ? "instruction" : "instructions"
        var text = "Drafted \(drafted) \(noun) — \u{2318}Z to undo."
        if needsWork > 0 {
            text += " \(needsWork) still \(needsWork == 1 ? "needs" : "need") work: review the text, then mark it Included."
        }
        return text
    }
}
