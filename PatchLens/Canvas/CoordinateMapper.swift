import Foundation
import CoreGraphics

/// 画像座標 <-> View 座標の変換を一箇所に集約する（docs/spec/10）。
/// - Image Coordinate: 原点=画像左上、単位=実ピクセル
/// - View Coordinate: 原点=View左上、単位=point、zoom/pan の影響を受ける
/// Retina scale と画像実ピクセルを混同しないこと。
struct CoordinateMapper {
    /// View 上での画像表示原点（pan 適用後）。
    var viewOrigin: CGPoint = .zero
    /// 表示倍率（zoom）。
    var zoom: CGFloat = 1.0
    /// 画像の Retina scale（例: 2.0）。
    var imageScale: CGFloat = 1.0
    /// この mapper を使うパネルの表示範囲（View Coordinate）。ズーム／pan 後もパネル自体は固定。
    /// バッジの描画とヒットテストへ同じ clip 境界を渡す。画像座標への変換には使わない。
    var viewBounds: CGRect? = nil

    func imageToView(_ rect: RectValue) -> CGRect {
        CGRect(
            x: viewOrigin.x + rect.x / imageScale * zoom,
            y: viewOrigin.y + rect.y / imageScale * zoom,
            width: rect.width / imageScale * zoom,
            height: rect.height / imageScale * zoom
        )
    }

    func viewToImage(_ rect: CGRect) -> RectValue {
        RectValue(
            x: (rect.origin.x - viewOrigin.x) / zoom * imageScale,
            y: (rect.origin.y - viewOrigin.y) / zoom * imageScale,
            width: rect.width / zoom * imageScale,
            height: rect.height / zoom * imageScale
        )
    }

    /// ドラッグ移動量を画像座標のデルタへ補正する。
    func scaleDragDelta(_ delta: CGSize) -> CGSize {
        CGSize(width: delta.width / zoom * imageScale,
               height: delta.height / zoom * imageScale)
    }

    func imageDeltaToView(_ delta: CGSize) -> CGSize {
        CGSize(width: delta.width / imageScale * zoom,
               height: delta.height / imageScale * zoom)
    }
}
