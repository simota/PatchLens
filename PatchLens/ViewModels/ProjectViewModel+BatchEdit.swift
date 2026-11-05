import Foundation
import CoreGraphics

/// 複数選択した注釈へ同じ値を設定する一括編集。単体編集と同じ更新 API を通すため、
/// 変更禁止 ⇔ constraint、除外理由の消去などの規約は単体編集と一致する。
enum AnnotationBulkEdit: Equatable {
    /// 状態を設定する。`.ignored` のとき `exclusionReason` が空でなければ全件へ同じ理由を書く
    /// （空なら各注釈の既存の理由を残す）。
    case status(AnnotationStatus, exclusionReason: String?)
    case priority(AnnotationPriority)
    case type(AnnotationType)
    case doNotChange(Bool)
}

// MARK: - Multi-selection editing / Duplicate / Reorder
extension ProjectViewModel {
    /// 操作対象の注釈 ID（配列順）。複数選択が無ければ単一選択を対象にする。
    /// 選択集合は一時状態のため、現存する注釈だけに絞り込む。
    var selectedAnnotationIDsInOrder: [Annotation.ID] {
        let targets = selectedAnnotationIDs.isEmpty
            ? Set([selectedAnnotationID].compactMap { $0 })
            : selectedAnnotationIDs
        return project.annotations.map(\.id).filter { targets.contains($0) }
    }

    var selectedAnnotationsInOrder: [Annotation] {
        let ids = Set(selectedAnnotationIDsInOrder)
        return project.annotations.filter { ids.contains($0.id) }
    }

    /// 2 件以上を選択中か。Inspector は単体エディタの代わりに一括編集を表示する。
    var hasMultipleAnnotationSelection: Bool {
        selectedAnnotationIDsInOrder.count >= 2
    }

    /// Changes 一覧の複数選択（⌘ / ⇧ クリック）を反映する。主選択は可能なら維持し、
    /// 外れた場合は配列順で最初の選択にする。存在しない ID は無視する。
    func setAnnotationSelection(_ ids: Set<Annotation.ID>) {
        let existing = ids.intersection(project.annotations.map(\.id))
        guard let first = project.annotations.first(where: { existing.contains($0.id) }) else {
            // nil の代入で selectedAnnotationIDs も空になる（didSet の同調規則）。
            selectedAnnotationID = nil
            return
        }
        let primary = selectedAnnotationID.flatMap { existing.contains($0) ? $0 : nil } ?? first.id
        selectedAnnotationIDs = existing
        selectedAnnotationID = primary
    }

    // MARK: Bulk edit

    /// 選択中（または `ids`）の注釈へ一括で値を設定し、1 つの Undo ステップにする。
    /// - Returns: 実際に内容が変わった注釈の件数。
    @discardableResult
    func applyBulkEdit(_ edit: AnnotationBulkEdit, to ids: [Annotation.ID]? = nil) -> Int {
        let targets = ids ?? selectedAnnotationIDsInOrder
        guard !targets.isEmpty else { return 0 }
        // 直前の編集（debounce 待ち）を先に確定し、一括編集だけを 1 ステップとして戻せるようにする。
        commitUndoCheckpoint()
        let previous = project.annotations
        for id in targets {
            guard let current = project.annotations.first(where: { $0.id == id }) else { continue }
            switch edit {
            case .status(let status, let reason):
                updateAnnotationStatus(status, for: id)
                if status == .ignored, let reason,
                   !reason.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    updateExclusionReason(reason, for: id)
                }
            case .priority(let priority):
                updateAnnotation(id: id, type: current.type, priority: priority)
            case .type(let type):
                updateAnnotation(id: id, type: type, priority: current.priority)
            case .doNotChange(let value):
                guard current.doNotChange != value else { continue }
                updateDoNotChange(value, for: id)
            }
        }
        let changed = zip(previous, project.annotations).filter { $0 != $1 }.count
        commitUndoCheckpoint()
        return changed
    }

    /// 一括編集の対象のうち、除外理由が未入力の件数（Exclude の確認表示用）。
    func missingExclusionReasonCount(in ids: [Annotation.ID]) -> Int {
        let targets = Set(ids)
        return project.annotations.filter {
            targets.contains($0.id)
                && ($0.status != .ignored
                    || ($0.exclusionReason?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true))
        }.count
    }

    // MARK: Duplicate

    var canDuplicateSelectedAnnotations: Bool {
        canCreateAnnotation && !selectedAnnotationIDsInOrder.isEmpty
    }

    /// 選択中の注釈を複製し、それぞれ元の直後に挿入する。複製は少しずらした位置に置き、
    /// 「要確認」にする（`AnnotationBatchEditor.duplicate`）。選択は複製へ移る。1 つの Undo ステップ。
    /// - Returns: 作成した複製の ID（配列順）。採番上限・保存不能な座標の注釈は複製しない。
    @discardableResult
    func duplicateSelectedAnnotations() -> [Annotation.ID] {
        let sources = selectedAnnotationsInOrder
        guard !sources.isEmpty, canCreateAnnotation else { return [] }
        commitUndoCheckpoint()
        let document = project
        var createdIDs: [Annotation.ID] = []
        for source in sources {
            var copy = AnnotationBatchEditor.duplicate(source, newID: source.id) { role in
                Self.pixelSize(of: role, in: document)
            }
            // 保存できない座標になる複製は作らない（採番も消費しない）。
            guard AnnotationBatchEditor.isPersistable(copy) else { continue }
            guard let id = nextAnnotationID() else { break }
            copy.id = id
            guard let sourceIndex = project.annotations.firstIndex(where: { $0.id == source.id }) else { continue }
            project.annotations.insert(copy, at: sourceIndex + 1)
            createdIDs.append(id)
        }
        if !createdIDs.isEmpty {
            setAnnotationSelection(Set(createdIDs))
        }
        commitUndoCheckpoint()
        return createdIDs
    }

    /// パネル役割に対応する画像の実ピクセル寸法。複製を画像内へ収めるために使う。
    nonisolated static func pixelSize(of role: AnnotationRectRole, in project: ProjectDocument) -> CGSize? {
        let asset: ImageAsset?
        switch role {
        case .target:
            asset = project.images.first { $0.role == .source && $0.variant == nil }
        case .before:
            asset = project.images.first { $0.role == .before }
        case .after:
            asset = project.images.first { $0.role == .after }
        case .variant(let key):
            asset = project.images.first { $0.variant?.key == key }
        }
        guard let asset, asset.hasValidPixelDimensions else { return nil }
        return CGSize(width: CGFloat(asset.width), height: CGFloat(asset.height))
    }

    // MARK: Reorder

    /// 選択中の注釈を並び替えられるか（メニュー・ボタンの活性制御）。
    func canMoveSelectedAnnotations(_ move: AnnotationOrderMove) -> Bool {
        let selected = Set(selectedAnnotationIDsInOrder)
        return AnnotationBatchEditor.reorderedIndices(
            isMoving: project.annotations.map { selected.contains($0.id) }, move
        ) != nil
    }

    /// 選択中の注釈をまとめて前後へ動かす。並び順は表示ラベル（A1..An）と
    /// instructions.md / annotations.json の読み順を決める。内部 ID と相互参照は変わらない。
    /// - Returns: 並びが変わったか。
    @discardableResult
    func moveSelectedAnnotations(_ move: AnnotationOrderMove) -> Bool {
        let selected = Set(selectedAnnotationIDsInOrder)
        guard let order = AnnotationBatchEditor.reorderedIndices(
            isMoving: project.annotations.map { selected.contains($0.id) }, move
        ) else { return false }
        commitUndoCheckpoint()
        let current = project.annotations
        project.annotations = order.map { current[$0] }
        commitUndoCheckpoint()
        return true
    }
}
