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
        // 再検出で D1… が別の領域へ振り直されるため、旧 ID の統合選択を新しい候補へ持ち越さない。
        selectedDiffGroupIDs = []
        diffOperationMessage = nil
    }

    // MARK: - Merge / Split（docs/spec/08「UI 上の差分候補操作」）

    /// 統合選択のうち、現存する candidate の ID（一覧の並び順）。
    var mergeableSelectedDiffGroupIDs: [DiffGroup.ID] {
        project.diffGroups
            .filter { $0.status == .candidate && selectedDiffGroupIDs.contains($0.id) }
            .map(\.id)
    }

    /// 統合選択を切り替える。candidate 以外は選択できない。
    func toggleDiffGroupSelection(_ id: DiffGroup.ID) {
        guard project.diffGroups.contains(where: { $0.id == id && $0.status == .candidate }) else {
            selectedDiffGroupIDs.remove(id)
            return
        }
        if selectedDiffGroupIDs.contains(id) {
            selectedDiffGroupIDs.remove(id)
        } else {
            selectedDiffGroupIDs.insert(id)
        }
    }

    /// 選択中の candidate を 1 件の候補へ統合する。2 件未満・統合不能なら nil を返し、何も変更しない。
    /// 統合結果は candidate のまま残り、Add で 1 件の注釈へ昇格できる（Undo 対象）。
    @discardableResult
    func mergeSelectedDiffGroups() -> DiffGroup? {
        guard !isDetectingDiffs,
              let result = DiffGroupEditor.merge(mergeableSelectedDiffGroupIDs, in: project.diffGroups) else {
            return nil
        }
        project.diffGroups = result.groups
        selectedDiffGroupIDs = []
        return result.merged
    }

    /// 1 件の candidate を、その領域内だけを細かい粒度で再検出した部分候補へ分割する。
    ///
    /// 機械的な等分割ではなく、領域内の実際の変更画素から連結成分を取り直す。現在の検出設定の
    /// セル幅を半分ずつ（最小 2px）にし、統合距離 0 で試して、2 件以上に分かれた最初の粒度を採用する。
    /// 分かれなかった場合は空配列を返し、候補を変更しない。
    /// 実行中に画像・ドキュメント・対象候補が変わった場合も結果を書き込まない（空配列）。
    func splitDiffGroup(_ id: DiffGroup.ID) async throws -> [DiffGroup] {
        guard let target = project.diffGroups.first(where: { $0.id == id }),
              target.status == .candidate,
              let region = target.afterRect ?? target.beforeRect else { return [] }
        guard let beforeImage = image(for: .before),
              let afterImage = image(for: .after),
              beforeImage.width == afterImage.width,
              beforeImage.height == afterImage.height else {
            throw PatchLensError.diffFailed
        }
        guard let crop = DiffGroupEditor.cropRect(
            for: region, imageWidth: beforeImage.width, imageHeight: beforeImage.height
        ) else { return [] }
        guard let beforeCrop = beforeImage.cropping(to: crop),
              let afterCrop = afterImage.cropping(to: crop) else {
            throw PatchLensError.diffFailed
        }

        let generation = documentGeneration
        let imageRevision = imageImportGeneration
        let beforeAssetAtStart = project.images.first { $0.role == .before }
        let afterAssetAtStart = project.images.first { $0.role == .after }
        let baseOptions = diffOptions

        var parts: [DiffGroup] = []
        for cellSize in DiffGroupEditor.splitCellSizes(from: baseOptions.cellSize) {
            var options = baseOptions
            options.cellSize = cellSize
            options.mergeDistance = 0
            let found = try await DiffEngine().detectDiffs(before: beforeCrop, after: afterCrop, options: options)
            if found.count >= 2 {
                parts = found
                break
            }
        }

        guard generation == documentGeneration,
              imageRevision == imageImportGeneration,
              project.images.first(where: { $0.role == .before }) == beforeAssetAtStart,
              project.images.first(where: { $0.role == .after }) == afterAssetAtStart,
              project.diffGroups.first(where: { $0.id == id }) == target,
              let result = DiffGroupEditor.replace(
                id, with: parts, origin: (x: crop.minX, y: crop.minY), in: project.diffGroups
              ) else {
            return []
        }
        project.diffGroups = result.groups
        selectedDiffGroupIDs.remove(id)
        return result.parts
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
