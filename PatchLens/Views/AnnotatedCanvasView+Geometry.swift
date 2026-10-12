import SwiftUI
import CoreGraphics

// MARK: - Geometry helpers (image size resolution + CoordinateMapper)
extension AnnotatedCanvasView {
    /// 指定 role の表示用画像サイズ（実ピクセル）。読み込み済み画像が最優先、無ければ asset の幅高さ。
    /// `.source` は従来通り role 不一致時に先頭 asset へフォールバックする（single モードの既存挙動）。
    func imageSize(image: CGImage?, role: ImageAsset.Role) -> CGSize {
        if let image {
            return CGSize(width: image.width, height: image.height)
        }
        let fallback: ImageAsset?
        if role == .source {
            fallback = viewModel.project.images.first(where: { $0.role == .source }) ?? viewModel.project.images.first
        } else {
            fallback = viewModel.project.images.first(where: { $0.role == role })
        }
        if let asset = fallback {
            return CGSize(width: max(1, asset.width), height: max(1, asset.height))
        }
        return CGSize(width: 1, height: 1)
    }

    func makeMapper(containerSize: CGSize, imageSize: CGSize) -> CoordinateMapper {
        let widthScale = containerSize.width / imageSize.width
        let heightScale = containerSize.height / imageSize.height
        let fitZoom = max(0.0001, min(widthScale, heightScale))
        // fit にユーザーズームを掛けた最終倍率。renderedSize も effectiveZoom で計算することで、
        // 拡大縮小しても画像が常にコンテナ中央（+panOffset）を軸にスケールする（zoom=1 では従来と一致）。
        let effectiveZoom = fitZoom * viewModel.canvasState.zoom
        let renderedSize = CGSize(width: imageSize.width * effectiveZoom, height: imageSize.height * effectiveZoom)
        let origin = CGPoint(
            x: (containerSize.width - renderedSize.width) / 2 + viewModel.canvasState.panOffset.width,
            y: (containerSize.height - renderedSize.height) / 2 + viewModel.canvasState.panOffset.height
        )
        return CoordinateMapper(
            viewOrigin: origin,
            zoom: effectiveZoom,
            imageScale: 1.0,
            viewBounds: CGRect(origin: .zero, size: containerSize)
        )
    }
}
