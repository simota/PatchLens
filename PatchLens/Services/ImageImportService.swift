import Foundation
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers

/// 画像ファイルを読み込み、ImageAsset とピクセルサイズ・scale を解決する。
struct ImageImportService {
    func loadImage(at url: URL) async throws -> (image: CGImage, asset: ImageAsset) {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else {
            throw PatchLensError.imageLoadFailed
        }
        let asset = ImageAsset(
            id: url.deletingPathExtension().lastPathComponent,
            role: .source,
            path: url.path,
            width: image.width,
            height: image.height,
            scale: Self.displayScale(of: source),
            alignmentOffset: nil
        )
        return (image, asset)
    }

    /// DPI メタデータから Retina 倍率を導く（72dpi=1.0、144dpi=2.0）。
    /// macOS のスクリーンショットは DPI を保持するためこれで @2x を判別できる。
    /// メタデータが無い・非標準値のときは 1.0（従来挙動）に倒す。manifest.json の
    /// `image.scale` 契約（「Retina 倍率」）はこの値を前提にしている。
    private static func displayScale(of source: CGImageSource) -> Double {
        guard let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let dpi = props[kCGImagePropertyDPIWidth] as? Double, dpi > 0 else {
            return 1.0
        }
        let scale = dpi / 72.0
        // 実用上の倍率は 1x/2x/3x。丸めて整数倍に一致するときだけ採用し、
        // 中途半端な DPI（印刷用 300dpi 等）は座標系を歪めないよう 1.0 のままにする。
        let rounded = scale.rounded()
        guard abs(scale - rounded) < 0.05, (1.0...3.0).contains(rounded) else { return 1.0 }
        return rounded
    }
}
