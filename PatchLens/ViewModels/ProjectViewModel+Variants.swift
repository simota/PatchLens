import Foundation
import CoreGraphics

// MARK: - variants モード（docs/spec/16）
extension ProjectViewModel {
    /// variants モードのパネル（images 配列順、variant 付き）。
    var variantAssets: [ImageAsset] {
        project.images.filter { $0.variant != nil }
    }

    /// ドロップ画像を新しい variant パネルとして取り込む。role は `.source`、
    /// variant キー/ラベルは未使用の番号で自動採番し、mode を `.variants` に切り替える。
    /// 複数の `.source` 画像が共存するため、キャッシュは role でなく asset.id をキーにする。
    func importImageAsNewVariant(at url: URL) async throws {
        let generation = documentGeneration
        let result = try await imageImportService.loadImage(at: url)
        guard generation == documentGeneration else { return }
        applyLoadedVariant(result)
    }

    /// 読み込み済みの画像を新しい variant パネルとして現在のドキュメントへ追加する。
    func applyLoadedVariant(_ result: (image: CGImage, asset: ImageAsset)) {
        var asset = result.asset
        asset.role = .source
        var index = variantAssets.count + 1
        // 削除を Undo したとき旧パネルへ戻せるよう、履歴内のキーも再利用しない。
        let existingKeys = Set(history.states.flatMap { $0.images.compactMap { $0.variant?.key } })
            .union(variantAssets.compactMap { $0.variant?.key })
        while existingKeys.contains("v\(index)") { index += 1 }
        asset.id = "v\(index)"
        asset.variant = VariantRef(key: "v\(index)", label: "Variant \(index)")
        applyImageImport { document in
            // 過去の履歴で同じキーのパネルが削除前の状態にある場合にも重複させない。
            document.images.removeAll { $0.variant?.key == asset.variant?.key }
            document.images.append(asset)
            document.mode = .variants
            document.verdicts = []
        }
        imageCache[asset.id] = result.image
        setEditorMode(.variants)
        if activeVariantKey == nil {
            activeVariantKey = asset.variant?.key
        }
    }

    /// variants モードのパネルラベルを更新する（Inspector から直接編集）。
    func updateVariantLabel(_ label: String, forKey key: String) {
        guard let index = project.images.firstIndex(where: { $0.variant?.key == key }) else { return }
        project.images[index].variant?.label = label
    }

    /// variants モードで指定パネル上に新規注釈を作成し、その variantRect を追加する。
    /// 注釈は mode=.variants、targetRect=nil で作成し、指定 variant の rect を variantRects に持つ。
    /// `isConstraint=true` のときは single モードの addConstraintAnnotation と同じ初期値
    /// （type=.constraint / doNotChange=true / 既定指示文 / status=.confirmed）で作る。
    @discardableResult
    func addVariantRectAnnotation(
        viewRect: CGRect,
        variantKey: String,
        mapper: CoordinateMapper,
        isConstraint: Bool = false
    ) -> Annotation? {
        addVariantRectAnnotation(
            imageRect: mapper.viewToImage(viewRect),
            variantKey: variantKey,
            isConstraint: isConstraint
        )
    }

    /// 画像座標版。pin のように「画像座標で固定サイズ」の矩形を作る呼び出し側が使う
    /// （ビュー座標サイズで渡すとズーム倍率によって注釈サイズが変わってしまう）。
    @discardableResult
    func addVariantRectAnnotation(
        imageRect: RectValue,
        variantKey: String,
        isConstraint: Bool = false
    ) -> Annotation? {
        guard let id = nextAnnotationID() else { return nil }
        let variantRect = VariantRect(variantKey: variantKey, rect: imageRect, callout: nil)
        let annotation = Annotation(
            id: id,
            type: isConstraint ? .constraint : .layout,
            mode: .variants,
            targetRect: nil,
            beforeRect: nil,
            afterRect: nil,
            callout: nil,
            instruction: isConstraint ? "Do not change this area." : "",
            before: nil,
            after: nil,
            priority: isConstraint ? .high : .medium,
            classification: nil,
            doNotChange: isConstraint,
            tags: [],
            status: isConstraint ? .confirmed : .candidate,
            variantRects: [variantRect]
        )
        project.annotations.append(annotation)
        selectedAnnotationID = annotation.id
        activeVariantKey = variantKey
        return annotation
    }

    /// 既存 variant パネルの画像だけを差し替える（key / label / 注釈の variantRects リンクは維持）。
    /// 「Replace」操作用。importImageAsNewVariant は新規パネル追加なので差し替えには使えない。
    func replaceVariantImage(key: String, url: URL) async throws {
        let generation = documentGeneration
        let result = try await imageImportService.loadImage(at: url)
        guard generation == documentGeneration,
              let existing = project.images.first(where: { $0.variant?.key == key }) else { return }
        var asset = result.asset
        asset.role = .source
        asset.id = key
        applyImageImport { document in
            guard let index = document.images.firstIndex(where: { $0.variant?.key == key }) else { return }
            // ラベルは Undo 対象なので、各時点のパネル情報を維持して画像だけを差し替える。
            var replacement = asset
            replacement.variant = document.images[index].variant
            document.images[index] = replacement
        }
        imageCache[existing.id] = nil
        imageCache[key] = result.image
    }

    /// 既存の選択注釈に新しいパネルの variantRect を追加・更新する（同一注釈を複数パネルにリンク）。
    /// 同一 variantKey が既にあれば上書き、なければ追加する。
    func addOrUpdateVariantRect(
        annotationID: Annotation.ID,
        variantKey: String,
        viewRect: CGRect,
        mapper: CoordinateMapper
    ) {
        guard let index = project.annotations.firstIndex(where: { $0.id == annotationID }) else { return }
        fillMissingMoveDelta(at: index)
        let updatesMoveSource = moveDestinationApplies(to: project.annotations[index], for: .variant(key: variantKey))
        let imageRect = mapper.viewToImage(viewRect)
        let newEntry = VariantRect(variantKey: variantKey, rect: imageRect, callout: nil)
        var rects = project.annotations[index].variantRects ?? []
        if let existing = rects.firstIndex(where: { $0.variantKey == variantKey }) {
            rects[existing] = newEntry
        } else {
            rects.append(newEntry)
        }
        project.annotations[index].variantRects = rects
        if updatesMoveSource { recomputeMoveDelta(at: index, source: imageRect) }
        activeVariantKey = variantKey
    }

    /// variants モードの注釈を variantKey ごとに移動する（ビュー座標の変位を画像座標に変換）。
    func moveVariantRect(
        annotationID: Annotation.ID,
        variantKey: String,
        viewTranslation: CGSize,
        mapper: CoordinateMapper
    ) {
        guard let index = project.annotations.firstIndex(where: { $0.id == annotationID }),
              let rectIndex = project.annotations[index].variantRects?.firstIndex(where: { $0.variantKey == variantKey })
        else { return }
        let updatesMoveSource = moveDestinationApplies(to: project.annotations[index], for: .variant(key: variantKey))
        let delta = mapper.scaleDragDelta(viewTranslation)
        project.annotations[index].variantRects?[rectIndex].rect.x += delta.width
        project.annotations[index].variantRects?[rectIndex].rect.y += delta.height
        if updatesMoveSource {
            recomputeMoveDelta(at: index, source: project.annotations[index].variantRects?[rectIndex].rect)
        }
    }

    /// variants モードの指示文オーバーライドを更新する。空文字は削除する。
    func updateVariantInstruction(_ instruction: String, variantKey: String, for id: Annotation.ID) {
        guard let index = project.annotations.firstIndex(where: { $0.id == id }) else { return }
        var instructions = project.annotations[index].variantInstructions ?? []
        let trimmed = instruction.trimmingCharacters(in: .whitespacesAndNewlines)
        if let existing = instructions.firstIndex(where: { $0.variantKey == variantKey }) {
            if trimmed.isEmpty {
                instructions.remove(at: existing)
            } else {
                instructions[existing].instruction = trimmed
            }
        } else if !trimmed.isEmpty {
            instructions.append(VariantInstruction(variantKey: variantKey, instruction: trimmed))
        }
        project.annotations[index].variantInstructions = instructions.isEmpty ? nil : instructions
        // 版別指示文が入った時点で注釈を確定する（single モードの updateInstruction と同じ規則）。
        // 確定しないと status=.candidate のままエクスポート（confirmed のみ描画）から脱落する。
        if !trimmed.isEmpty {
            project.annotations[index].status = .confirmed
            project.annotations[index].exclusionReason = nil
        }
    }

    /// variants モードで指定 variantKey の variantRect を削除する。
    func removeVariantRect(annotationID: Annotation.ID, variantKey: String) {
        guard let index = project.annotations.firstIndex(where: { $0.id == annotationID }) else { return }
        if project.annotations[index].variantRects?.contains(where: { $0.variantKey == variantKey }) == true {
            fillMissingMoveDelta(at: index)
        }
        project.annotations[index].variantRects?.removeAll { $0.variantKey == variantKey }
        project.annotations[index].variantInstructions?.removeAll { $0.variantKey == variantKey }
        // 空配列は nil に正規化する（deleteVariant / updateVariantInstruction と同じ規約）。
        // 残すと annotations.json に schema が禁じる空の `variantRects: []` を書き出す。
        // 注釈自体は残し、領域の無い確定注釈は orphan-annotation 診断で知らせる。
        if project.annotations[index].variantRects?.isEmpty == true {
            project.annotations[index].variantRects = nil
        }
        if project.annotations[index].variantInstructions?.isEmpty == true {
            project.annotations[index].variantInstructions = nil
        }
    }

    /// ユーザー操作としてのパネル削除（サイドバーのゴミ箱・コンテキストメニュー）。
    /// debounce 待ちの直前の編集（rect のドラッグ・ラベル変更等）と削除を別の Undo ステップにする
    ///（`deleteAnnotationAsUndoStep` と同じ理由）。
    func deleteVariantAsUndoStep(key: String) {
        commitUndoCheckpoint()
        deleteVariant(key: key)
        commitUndoCheckpoint()
    }

    /// variants パネル（variant 画像）を 1 つ削除し、それを参照する従属データをすべて掃除する。
    /// `importImageAsNewVariant` の逆操作。掃除しないと variantRects / Correspondence の imageRef /
    /// ZoomInset の variantCropRects が、消えた variantKey を指すダングリング参照として残る。
    func deleteVariant(key: String) {
        // 画像とキャッシュ（variants では imageCache のキーは asset.id == variant key）。
        if let asset = project.images.first(where: { $0.variant?.key == key }) {
            imageCache[asset.id] = nil
        }
        project.images.removeAll { $0.variant?.key == key }

        // 注釈: 該当 variant の rect / instruction を除去。この削除で最後の rect を失った variants 注釈は
        // 無描画（targetRect も無い）なので注釈ごと削除する（deleteAnnotation が従属も掃除）。
        // 削除前から rect の無い注釈（removeVariantRect が意図して残した orphan）は、
        // このパネルと無関係なので巻き込まない。
        var emptied: [Annotation.ID] = []
        for i in project.annotations.indices {
            let hadRectOnDeletedVariant = project.annotations[i].variantRects?
                .contains { $0.variantKey == key } == true
            project.annotations[i].variantRects?.removeAll { $0.variantKey == key }
            project.annotations[i].variantInstructions?.removeAll { $0.variantKey == key }
            // 空配列は nil に正規化する（removeVariantRect / updateVariantInstruction と同じ規約）。
            // 残すと annotations.json に schema が禁じる空配列を書き出す。
            if project.annotations[i].variantRects?.isEmpty == true {
                project.annotations[i].variantRects = nil
                if hadRectOnDeletedVariant, project.annotations[i].mode == .variants {
                    emptied.append(project.annotations[i].id)
                }
            }
            if project.annotations[i].variantInstructions?.isEmpty == true {
                project.annotations[i].variantInstructions = nil
            }
        }
        for id in emptied { deleteAnnotation(id: id) }

        // ZoomInset: 該当 variant の crop を除去。variants 用 crop が空になったら inset ごと削除。
        for i in project.zoomInsets.indices {
            project.zoomInsets[i].variantCropRects?.removeAll { $0.variantKey == key }
        }
        project.zoomInsets.removeAll { $0.variantCropRects?.isEmpty == true }

        // Correspondence: その variant を端点に持つものは成立しないため削除し、選択/pending も補正。
        let removedCorrespondenceIDs = Set(project.correspondences
            .filter { isVariantRef($0.reference.imageRef, key) || isVariantRef($0.target.imageRef, key) }
            .map { $0.id })
        project.correspondences.removeAll { removedCorrespondenceIDs.contains($0.id) }
        if let sel = selectedCorrespondenceID, removedCorrespondenceIDs.contains(sel) {
            selectedCorrespondenceID = nil
        }
        if let pending = pendingCorrespondenceReference, isVariantRef(pending.imageRef, key) {
            pendingCorrespondenceReference = nil
        }

        // マスク: そのパネルの画像だけに向けたマスクは適用先が無くなるため削除する。残すと、後で
        // 同じキーを得た別のパネル画像へ意図しないマスクが焼き込まれる（画像指定の無いマスクは残す）。
        let removedRedactionIDs = Set(project.redactions
            .filter { $0.imageRef.map { isVariantRef($0, key) } ?? false }
            .map(\.id))
        project.redactions.removeAll { removedRedactionIDs.contains($0.id) }
        if let sel = selectedRedactionID, removedRedactionIDs.contains(sel) {
            selectedRedactionID = nil
        }

        // アクティブパネルが消えたら残りの先頭へ寄せる（無ければ nil）。
        if activeVariantKey == key {
            activeVariantKey = variantAssets.first?.variant?.key
        }
    }

    private func isVariantRef(_ ref: ImageRef, _ key: String) -> Bool {
        ref.kind == .variant && ref.value == key
    }

    /// variants モードの指定パネル上でビュー点に対応する注釈 ID を返す。
    /// `annotationID` に `.variant(key:)` 役割で委譲し、rect 本体に加えて ID バッジ・
    /// move 移動先 ghost・コネクタ線も single/beforeAfter と同等にヒットさせる
    /// （variantRects だけの判定だと、ghost 上のドラッグが既存 move 注釈の更新にならず
    /// 二重注釈を生む／バッジクリックで選択できない）。
    func variantAnnotationID(atViewPoint point: CGPoint, variantKey: String, mapper: CoordinateMapper) -> Annotation.ID? {
        annotationID(atViewPoint: point, mapper: mapper, rectRole: .variant(key: variantKey))
    }
}
