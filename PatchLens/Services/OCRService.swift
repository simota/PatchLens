import Foundation
import CoreGraphics
import Vision

/// テキスト領域候補の抽出（将来拡張: alignment / text_changed 分類に利用）。
struct OCRService {
    struct TextRegion {
        var rect: RectValue
        var text: String
        var confidence: Float
    }

    func recognizeText(in image: CGImage) async throws -> [TextRegion] {
        _ = image
        return []
    }
}
