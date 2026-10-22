import Foundation
import CoreGraphics
import CoreImage

/// エクスポート画像にのみ Redaction（個人情報マスク）を適用するヘルパー（docs/spec/07）。
/// ソース画像ファイルは書き換えず、ラスタライズ用の CGImage を生成して返す。
/// MVP では `.blur`（ガウシアンブラー）のみ対応。
///
/// 座標系の注意:
/// - `Redaction.rect` は Image Coordinate（原点=画像左上、単位=実ピクセル）。
/// - CGImage / CIImage は原点が左下のため、y 軸を反転する必要がある:
///   `cgY = imageHeight - rect.y - rect.height`
///   （例: 画像上端付近の rect は y が小さい → CG では y が大きい = 上端側になる）。
struct RedactionApplier {
    /// プロセス全体で再利用する CIContext（rect ごとの生成は高コストなため共有する）。
    private let ciContext = CIContext(options: [.useSoftwareRenderer: false])

    /// `image` に `redactions` を適用した CGImage を返す。
    /// redactions が空のときは `image` をそのまま返す（CIContext を一切起動しない）。
    /// 合成に失敗した場合は throw する（未マスク画像を黙って返すと PII が出力に漏れるため）。
    func redacted(_ image: CGImage, redactions: [Redaction]) throws -> CGImage {
        guard !redactions.isEmpty else { return image }

        let width = image.width
        let height = image.height
        let base = CIImage(cgImage: image)
        var composite = base

        for redaction in redactions {
            // Image Coordinate（左上原点）→ CoreImage 座標（左下原点）へ y 反転。
            let cgRect = CGRect(
                x: redaction.rect.x,
                y: CGFloat(height) - redaction.rect.y - redaction.rect.height,
                width: redaction.rect.width,
                height: redaction.rect.height
            ).integral.intersection(CGRect(x: 0, y: 0, width: width, height: height))
            guard !cgRect.isNull, !cgRect.isEmpty else { continue }

            // スタイルは網羅 switch で処理する。`where style == .blur` フィルタだと、将来
            // スタイルを追加したとき未対応 redaction が黙ってスキップされ未マスク PII が
            // 出力に漏れる。網羅 switch ならコンパイルエラーで実装が強制される。
            let masked: CIImage
            switch redaction.style {
            case .blur:
                // 透明エッジのにじみを防ぐため、ブラー前に対象領域を端まで拡張する（clamp）。
                let radius = max(1, redaction.radius)
                // 重なるマスクも適用済み画像から作る。原本から作ると、後の弱いブラーが
                // 先の強いマスクを上書きして詳細を復元してしまう。
                masked = composite
                    .cropped(to: cgRect)
                    .clampedToExtent()
                    .applyingGaussianBlur(sigma: radius)
                    .cropped(to: cgRect)
            }

            // マスク済みパッチで領域を置換する。`composited(over:)` は source-over 合成のため、
            // 透過画像ではパッチの α が 1 未満の画素で原画素が `1 - α` の割合で透け、透明背景上の
            // 文字等がほぼそのまま読めてしまう。矩形内は mask=1 でパッチだけを採用する。
            let regionMask = CIImage(color: .white).cropped(to: cgRect)
                .composited(over: CIImage(color: .black))
            composite = masked.applyingFilter("CIBlendWithMask", parameters: [
                kCIInputBackgroundImageKey: composite,
                kCIInputMaskImageKey: regionMask,
            ])
        }

        guard let result = ciContext.createCGImage(
            composite,
            from: CGRect(x: 0, y: 0, width: width, height: height)
        ) else {
            // 未マスク画像へのフォールバックは PII 漏えいになるため、エクスポート自体を失敗させる。
            throw PatchLensError.redactionFailed
        }
        return result
    }
}
