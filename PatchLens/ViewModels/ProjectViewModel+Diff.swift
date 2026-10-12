import Foundation

extension ProjectViewModel {
    func detectDiffs(options: DiffOptions) async throws {
        guard let beforeImage = image(for: .before),
              let afterImage = image(for: .after) else {
            throw PatchLensError.diffFailed
        }

        let generation = documentGeneration
        let imageRevision = imageImportGeneration
        // documentGeneration は New / Open しか検出できない。同一ドキュメント内で
        // before/after 画像が差し替わった場合も、旧画像の座標系で出た diffGroups を
        // 新画像へ書き込んではならないため、開始時点のアセット識別を捕捉して照合する。
        let beforeAssetAtStart = project.images.first { $0.role == .before }
        let afterAssetAtStart = project.images.first { $0.role == .after }
        let groups = try await DiffEngine().detectDiffs(
            before: beforeImage,
            after: afterImage,
            options: options
        )
        // 検出中（数秒かかり得る）に New / Open でドキュメントが差し替わった、
        // または before/after 画像が再取り込みで差し替わっていたら、
        // 旧画像由来の結果を書き込まない。
        guard generation == documentGeneration,
              imageRevision == imageImportGeneration,
              project.images.first(where: { $0.role == .before }) == beforeAssetAtStart,
              project.images.first(where: { $0.role == .after }) == afterAssetAtStart else { return }
        project.diffGroups = Self.carryOverDiffStatuses(from: project.diffGroups, to: groups)
    }

    /// 再検出の結果へ、矩形が一致する既存グループの confirmed / ignored 状態を引き継ぐ。
    /// 引き継がないと Accept 済みの差分が candidate として復活し、昇格済み注釈と候補ハイライトが
    /// 二重表示になる（再 Accept で注釈も重複する）。
    private static func carryOverDiffStatuses(from old: [DiffGroup], to new: [DiffGroup]) -> [DiffGroup] {
        let resolved = old.filter { $0.status != .candidate }
        guard !resolved.isEmpty else { return new }
        var result = new
        for index in result.indices {
            if let match = resolved.first(where: {
                $0.beforeRect == result[index].beforeRect && $0.afterRect == result[index].afterRect
            }) {
                result[index].status = match.status
            }
        }
        return result
    }

    /// 差分候補を編集可能な注釈へ昇格させる。昇格後は元の DiffGroup を候補集合から外す
    /// （status を .confirmed にする）ため、黄色の候補ハイライトと注釈が二重表示されない。
    /// 採番容量が無い場合は nil を返し、候補の状態や選択を変更しない。
    @discardableResult
    func acceptDiffGroup(_ group: DiffGroup) -> Annotation? {
        guard let id = nextAnnotationID() else { return nil }
        let annotation = Annotation(
            id: id,
            type: .layout,
            mode: .beforeAfter,
            targetRect: nil,
            beforeRect: group.beforeRect,
            afterRect: group.afterRect,
            callout: nil,
            instruction: "",
            before: nil,
            after: nil,
            priority: .medium,
            classification: group.classification,
            doNotChange: false,
            tags: [],
            status: .candidate
        )
        project.annotations.append(annotation)
        selectedAnnotationID = annotation.id
        if let index = project.diffGroups.firstIndex(where: { $0.id == group.id }) {
            project.diffGroups[index].status = .confirmed
        }
        return annotation
    }

    /// 差分候補を採用せず無視する。候補リストとキャンバスのハイライトから除外される。
    func ignoreDiffGroup(_ group: DiffGroup) {
        guard let index = project.diffGroups.firstIndex(where: { $0.id == group.id }) else { return }
        project.diffGroups[index].status = .ignored
    }

    func acceptAllDiffGroups() {
        // 受理中に diffGroups を変更するため、候補のスナップショットを走査する。
        let candidates = project.diffGroups.filter { $0.status == .candidate }
        for group in candidates {
            guard acceptDiffGroup(group) != nil else { break }
        }
    }
}
