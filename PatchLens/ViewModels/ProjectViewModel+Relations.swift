import Foundation
import CoreGraphics

// MARK: - Relations（2注釈間の関係, docs/spec/07）
extension ProjectViewModel {
    /// relation ツールのタップ。2 つの注釈を順に選ぶと Relation を確定する。
    /// 1 回目: from を保持して選択強調。2 回目（別注釈）: Relation を生成。空白タップ: キャンセル。
    /// `rectRole`: タップ元パネルの役割。beforeAfter パネルの注釈は before/afterRect しか
    /// 持たないため、既定の .target でヒットテストすると一切ヒットしない（無反応になる）。
    @discardableResult
    func relationTap(atViewPoint point: CGPoint, mapper: CoordinateMapper, rectRole: AnnotationRectRole = .target) -> Relation? {
        let hit = annotationID(atViewPoint: point, mapper: mapper, rectRole: rectRole)
        guard let hit else {
            // 空白タップは選択中の from を解除する。
            pendingRelationFromID = nil
            return nil
        }
        guard let from = pendingRelationFromID else {
            // 1 つ目の注釈を from として保持する。
            pendingRelationFromID = hit
            selectedAnnotationID = hit
            return nil
        }
        // 自分自身へは関係を張れない。
        if from == hit { return nil }
        // R-4: 作成時の kind は nextRelationKind（ツールバーで選択 / last-used）。align のみ axis を持つ。
        let relation = Relation(
            id: nextRelationID(),
            from: from,
            to: hit,
            kind: nextRelationKind,
            axis: nextRelationKind == .align ? .top : nil
        )
        project.relations.append(relation)
        pendingRelationFromID = nil
        selectedAnnotationID = hit
        return relation
    }

    func deleteRelation(id: String) {
        project.relations.removeAll { $0.id == id }
    }

    func updateRelationKind(_ kind: RelationKind, for id: String) {
        guard let index = project.relations.firstIndex(where: { $0.id == id }) else { return }
        project.relations[index].kind = kind
        // R-4: 直近に選んだ kind を次回作成の既定に引き継ぐ（sticky last-used）。
        nextRelationKind = kind
        // align 以外では axis を持たない。align へ切り替えたら既定 .top を補う。
        if kind == .align {
            if project.relations[index].axis == nil {
                project.relations[index].axis = .top
            }
        } else {
            project.relations[index].axis = nil
        }
    }

    func updateRelationAxis(_ axis: RelationAxis?, for id: String) {
        guard let index = project.relations.firstIndex(where: { $0.id == id }) else { return }
        project.relations[index].axis = axis
    }

    /// R-2: Relation の目標値（"24px" / "space.400"）を更新する。空文字は nil 化する。
    func updateRelationValue(_ value: String?, for id: String) {
        guard let index = project.relations.firstIndex(where: { $0.id == id }) else { return }
        let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines)
        project.relations[index].value = (trimmed?.isEmpty ?? true) ? nil : trimmed
    }
}
