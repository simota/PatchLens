import Foundation
import CoreGraphics

extension ProjectViewModel {
    /// ビュー座標の 2 点で囲む領域を画像座標の切り出し矩形に変換し、ZoomInset を作る。
    /// single モード（target）では `afterCropRect`、beforeAfter の before パネルでは
    /// `beforeCropRect`、after パネルでは `afterCropRect` に格納する（座標系はパネルごとに独立
    /// しているため、before パネルの座標を after の切り出し矩形にしてはならない）。
    /// variants パネル（`.variant(key)`）では `variantCropRects` に格納する（docs/spec/16。
    /// before/afterCropRect に入れると SheetRenderer+ZoomedDetails が別パネルの座標で切り出す）。
    @discardableResult
    func addZoomInset(from start: CGPoint, to end: CGPoint, mapper: CoordinateMapper, rectRole: AnnotationRectRole = .target) -> ZoomInset {
        let viewRect = CGRect(
            x: min(start.x, end.x),
            y: min(start.y, end.y),
            width: abs(end.x - start.x),
            height: abs(end.y - start.y)
        )
        let cropRect = mapper.viewToImage(viewRect)
        // パネル役割ごとの格納先（rectRole と格納フィールドの対応を崩さない）。
        let beforeCropRect: RectValue?
        let afterCropRect: RectValue?
        let variantCropRects: [VariantCropRect]?
        switch rectRole {
        case .before:
            beforeCropRect = cropRect
            afterCropRect = nil
            variantCropRects = nil
        case .variant(let key):
            beforeCropRect = nil
            afterCropRect = nil
            variantCropRects = [VariantCropRect(variantKey: key, cropRect: cropRect)]
        case .target, .after:
            beforeCropRect = nil
            afterCropRect = cropRect
            variantCropRects = nil
        }
        // 選択中の注釈があればリンクする（画像とテキスト指示の ID 同期、deleteAnnotation の
        // 従属掃除、missing-zoom 診断の解消判定はこのリンクを前提にしている）。
        let inset = ZoomInset(
            id: nextZoomInsetID(),
            annotationId: selectedAnnotationID ?? "",
            title: "",
            beforeCropRect: beforeCropRect,
            afterCropRect: afterCropRect,
            variantCropRects: variantCropRects,
            magnification: 2.5,
            caption: nil
        )
        project.zoomInsets.append(inset)
        return inset
    }

    /// ZoomInset と注釈のリンクを付け替える（nil 解除可）。
    func linkZoomInset(id: ZoomInset.ID, toAnnotation annotationID: Annotation.ID?) {
        guard let index = project.zoomInsets.firstIndex(where: { $0.id == id }) else { return }
        project.zoomInsets[index].annotationId = annotationID ?? ""
    }

    func deleteZoomInset(id: ZoomInset.ID) {
        project.zoomInsets.removeAll { $0.id == id }
    }

    func updateZoomInsetCaption(_ caption: String, for id: ZoomInset.ID) {
        guard let index = project.zoomInsets.firstIndex(where: { $0.id == id }) else { return }
        project.zoomInsets[index].caption = caption.isEmpty ? nil : caption
    }

    func updateZoomInsetMagnification(_ magnification: Double, for id: ZoomInset.ID) {
        guard let index = project.zoomInsets.firstIndex(where: { $0.id == id }) else { return }
        project.zoomInsets[index].magnification = magnification
    }
}
