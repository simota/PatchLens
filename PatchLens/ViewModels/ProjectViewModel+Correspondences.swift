import Foundation
import CoreGraphics

// MARK: - Correspondences（画像跨ぎ基準→対象, docs/spec/17）
extension ProjectViewModel {
    /// アクティブパネル／モードから ImageRef を判定する。
    /// variants モードでは `variantKey` を `kind=.variant` の値に、
    /// beforeAfter では `rectRole`（before/after）に、single では `role=source` に変換する。
    func imageRef(forVariantKey variantKey: String? = nil) -> ImageRef {
        switch editorMode {
        case .variants:
            if let key = variantKey ?? activeVariantKey {
                return ImageRef(kind: .variant, value: key)
            }
            // variant 不明時のフォールバック（通常は起こらない）。
            return ImageRef(kind: .role, value: ImageAsset.Role.source.rawValue)
        case .beforeAfter:
            // beforeAfter では variantKey が nil の場合 before/after は呼び元が判断する。
            // ここでは activeVariantKey を流用せず、役割別に呼び元が渡す想定。
            return ImageRef(kind: .role, value: ImageAsset.Role.before.rawValue)
        case .single:
            return ImageRef(kind: .role, value: ImageAsset.Role.source.rawValue)
        }
    }

    /// 役割（before/after/source）から ImageRef を返す。beforeAfter パネル用。
    func imageRef(forRole role: ImageAsset.Role) -> ImageRef {
        ImageRef(kind: .role, value: role.rawValue)
    }

    /// correspondence ツールのドラッグ確定。
    /// 1段階目（pendingCorrespondenceReference == nil）: reference エンドポイントを保持。
    /// 2段階目: target エンドポイントを確定し Correspondence を生成。自己参照（同一エンドポイント）は拒否。
    @discardableResult
    func correspondenceDrag(
        viewRect: CGRect,
        imageRef: ImageRef,
        mapper: CoordinateMapper
    ) -> Correspondence? {
        let imageRect = mapper.viewToImage(viewRect)
        let rectValue = imageRect
        let endpoint = CorrespondenceEndpoint(imageRef: imageRef, rect: rectValue)

        guard let reference = pendingCorrespondenceReference else {
            // 1段階目: 基準を保持する。
            pendingCorrespondenceReference = endpoint
            return nil
        }
        // 自己参照チェック（同一 imageRef かつほぼ同一 rect）。
        if reference.imageRef == imageRef,
           abs(reference.rect.x - rectValue.x) < 2,
           abs(reference.rect.y - rectValue.y) < 2 {
            return nil
        }
        // 2段階目: 確定し追加する。
        let correspondence = Correspondence(
            id: nextCorrespondenceID(),
            reference: reference,
            target: endpoint,
            parity: .mismatch,
            instruction: "",
            priority: .medium
        )
        project.correspondences.append(correspondence)
        pendingCorrespondenceReference = nil
        selectedCorrespondenceID = correspondence.id
        return correspondence
    }

    /// pending 状態をキャンセルする。
    func cancelCorrespondence() {
        pendingCorrespondenceReference = nil
    }

    func deleteCorrespondence(id: String) {
        project.correspondences.removeAll { $0.id == id }
        if selectedCorrespondenceID == id {
            selectedCorrespondenceID = nil
        }
    }

    func updateCorrespondenceParity(_ parity: ParityKind, for id: String) {
        guard let index = project.correspondences.firstIndex(where: { $0.id == id }) else { return }
        project.correspondences[index].parity = parity
    }

    func updateCorrespondenceInstruction(_ instruction: String, for id: String) {
        guard let index = project.correspondences.firstIndex(where: { $0.id == id }) else { return }
        project.correspondences[index].instruction = instruction
    }

    func updateCorrespondencePriority(_ priority: AnnotationPriority, for id: String) {
        guard let index = project.correspondences.firstIndex(where: { $0.id == id }) else { return }
        project.correspondences[index].priority = priority
    }

    var selectedCorrespondence: Correspondence? {
        guard let id = selectedCorrespondenceID else { return nil }
        return project.correspondences.first { $0.id == id }
    }
}
