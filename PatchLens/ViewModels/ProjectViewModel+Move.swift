import Foundation
import CoreGraphics

// MARK: - Move annotations (docs/spec/07)
extension ProjectViewModel {
    /// move ツールのドラッグ（移動元→移動先）から move 注釈を新規作成する。
    /// 移動元は始点中心の既定矩形（画像座標 48×32）、移動先は同寸で終点中心。`moveDelta` を導出する。
    @discardableResult
    func addMoveAnnotation(
        from start: CGPoint,
        to end: CGPoint,
        mapper: CoordinateMapper,
        rectRole: AnnotationRectRole = .target
    ) -> Annotation? {
        guard let id = nextAnnotationID() else { return nil }
        let startCenter = mapper.viewToImage(CGRect(origin: start, size: .zero))
        let endCenter = mapper.viewToImage(CGRect(origin: end, size: .zero))
        let width: CGFloat = 48
        let height: CGFloat = 32
        let source = RectValue(x: startCenter.x - width / 2, y: startCenter.y - height / 2, width: width, height: height)
        let dest = RectValue(x: endCenter.x - width / 2, y: endCenter.y - height / 2, width: width, height: height)
        let delta = MoveDelta(dx: endCenter.x - startCenter.x, dy: endCenter.y - startCenter.y)
        var annotation = Annotation(
            id: id,
            type: .move,
            mode: project.mode,
            targetRect: nil,
            beforeRect: nil,
            afterRect: nil,
            callout: nil,
            instruction: "",
            before: nil,
            after: nil,
            priority: .medium,
            classification: nil,
            doNotChange: false,
            tags: [],
            status: .candidate,
            shape: .rect,
            destinationRect: dest,
            destinationAnchor: nil,
            moveDelta: delta
        )
        assignMoveSource(source, for: rectRole, to: &annotation)
        project.annotations.append(annotation)
        selectedAnnotationID = annotation.id
        return annotation
    }

    /// 既存注釈を move 化し、移動先を指定点に同寸で置く。移動元(`targetRect`)は維持し、
    /// `destinationRect` と `moveDelta`（中心差分）を設定する。
    /// 移動先 ghost はキャンバスでも annotated.png でも rect 形状にしか描かれないため、
    /// arrow / text / freehand は move 化しない（Markdown / JSON だけが move を名乗るのを防ぐ）。
    func setMoveDestination(
        toViewPoint point: CGPoint,
        for id: Annotation.ID,
        mapper: CoordinateMapper,
        rectRole: AnnotationRectRole = .target
    ) {
        guard let index = project.annotations.firstIndex(where: { $0.id == id }),
              project.annotations[index].shape == .rect,
              let source = rect(of: project.annotations[index], for: rectRole) else { return }
        let center = mapper.viewToImage(CGRect(origin: point, size: .zero))
        let dest = RectValue(
            x: center.x - source.width / 2,
            y: center.y - source.height / 2,
            width: source.width,
            height: source.height
        )
        project.annotations[index].type = .move
        project.annotations[index].destinationRect = dest
        project.annotations[index].destinationAnchor = nil
        recomputeMoveDelta(at: index, source: source)
    }

    /// この役割のパネルに move の移動先 ghost（+ コネクタ矢印・`A→` バッジ）を描いてよいか。
    ///
    /// `destinationRect`/`moveDelta` は注釈に 1 組しか持てず（docs/spec/07 では single モード
    /// 専用）、設定・再計算したパネルの画像座標系に載っている。パネルごとの座標系は独立
    /// （docs/spec/06）なので、「source 中心 + delta ≒ destination 中心」が成り立つ役割
    /// だけが同一座標系にある。それ以外のパネルへ描くと解像度の異なる空間へ矩形を
    /// 投影してしまい、ghost・矢印・Δ ラベルが無関係な位置に着地する。
    /// 旧形式などで delta が省略されている場合は、全パネルを通じて移動元が一つのときだけ
    /// そのパネルへ帰属させる。複数の移動元からは所有パネルを推測しない。
    /// #TODO(agent): destination を役割/パネル単位で持てるようにするには docs/spec/07 と
    /// schemas/annotation.schema.json の改訂が先（スキーマ判断）。
    func moveDestinationApplies(to annotation: Annotation, for role: AnnotationRectRole) -> Bool {
        guard annotation.type == .move,
              let source = rect(of: annotation, for: role),
              let dest = annotation.destinationRect else { return false }
        guard let delta = annotation.moveDelta else {
            return singleMoveSource(in: annotation) != nil
        }
        let tolerance: CGFloat = 0.5
        let expectedX = source.x + source.width / 2 + delta.dx
        let expectedY = source.y + source.height / 2 + delta.dy
        return abs((dest.x + dest.width / 2) - expectedX) <= tolerance
            && abs((dest.y + dest.height / 2) - expectedY) <= tolerance
    }

    /// move 指定を解除して通常注釈へ戻す。
    func clearMoveDestination(for id: Annotation.ID) {
        guard let index = project.annotations.firstIndex(where: { $0.id == id }) else { return }
        project.annotations[index].destinationRect = nil
        project.annotations[index].destinationAnchor = nil
        project.annotations[index].moveDelta = nil
        if project.annotations[index].type == .move {
            project.annotations[index].type = .layout
        }
    }

    /// `targetRect` と `destinationRect` の中心差分から `moveDelta` を導出する。
    func recomputeMoveDelta(at index: Int) {
        recomputeMoveDelta(at: index, source: project.annotations[index].targetRect)
    }

    /// 指定された移動元矩形と `destinationRect` の中心差分から `moveDelta` を導出する。
    func recomputeMoveDelta(at index: Int, source: RectValue?) {
        guard let source,
              let dest = project.annotations[index].destinationRect else { return }
        let dx = (dest.x + dest.width / 2) - (source.x + source.width / 2)
        let dy = (dest.y + dest.height / 2) - (source.y + source.height / 2)
        // 個々の rect が保存可能でも、その中心差分は整数の表現範囲を超え得る。
        // 導出値を補完しただけで、それまで読み書きできた旧形式を保存不能にしない。
        guard [dx, dy].allSatisfy({ $0.isFinite && Int(exactly: Double($0).rounded()) != nil }) else { return }
        project.annotations[index].moveDelta = MoveDelta(dx: dx, dy: dy)
    }

    /// パネルの追加・削除で一意な移動元の情報を失う前に、省略された導出値を補完する。
    /// 明示済みの delta や、所有パネルが曖昧な注釈は変更しない。
    func fillMissingMoveDelta(at index: Int) {
        let annotation = project.annotations[index]
        guard annotation.type == .move, annotation.moveDelta == nil,
              let source = singleMoveSource(in: annotation) else { return }
        recomputeMoveDelta(at: index, source: source)
    }

    private func singleMoveSource(in annotation: Annotation) -> RectValue? {
        let sources = [annotation.targetRect, annotation.beforeRect, annotation.afterRect].compactMap { $0 }
            + (annotation.variantRects?.map(\.rect) ?? [])
        return sources.count == 1 ? sources.first : nil
    }

    private func assignMoveSource(_ source: RectValue, for role: AnnotationRectRole, to annotation: inout Annotation) {
        switch role {
        case .target:
            annotation.targetRect = source
        case .before:
            annotation.beforeRect = source
        case .after:
            annotation.afterRect = source
        case .variant(let key):
            annotation.variantRects = [VariantRect(variantKey: key, rect: source, callout: nil)]
        }
    }
}
