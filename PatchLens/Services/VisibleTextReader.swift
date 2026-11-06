import CoreGraphics
import Foundation
import Vision

/// 画像の一部に表示されている文字列を、端末内（Vision）で読み取る（docs/spec/07 `visibleText`）。
///
/// 画像はネットワークへ送らない。呼び出し側はマスク（Redaction）を適用した画像を渡し、
/// 結果は `VisibleText.lines(from:excluding:)` でマスクに重なる行を捨ててから保存する。
enum VisibleTextReader {
    /// `region`（`image` の Image Coordinate）にある文字を、行ごとの位置付きで返す。
    /// 返す矩形も `image` 全体の Image Coordinate。領域が画像と重ならなければ空配列。
    static func recognize(in image: CGImage, region: RectValue) throws -> [VisibleText.RecognizedLine] {
        guard let clamped = VisibleText.clampedPixelRect(region, imageWidth: image.width, imageHeight: image.height),
              let crop = image.cropping(to: CGRect(x: clamped.x, y: clamped.y, width: clamped.width, height: clamped.height))
        else { return [] }

        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        // 検索語として使うため、辞書による補正で表示と違う語へ書き換えない。
        request.usesLanguageCorrection = false
        request.automaticallyDetectsLanguage = true
        if let supported = try? request.supportedRecognitionLanguages() {
            let preferred = Locale.preferredLanguages.compactMap { language -> String? in
                let code = language.split(separator: "-").first.map(String.init) ?? language
                return supported.first { $0 == language || $0.hasPrefix(code + "-") || $0 == code }
            }
            var languages: [String] = []
            for language in preferred + ["en-US"] where supported.contains(language) && !languages.contains(language) {
                languages.append(language)
            }
            if !languages.isEmpty { request.recognitionLanguages = languages }
        }

        try VNImageRequestHandler(cgImage: crop, options: [:]).perform([request])
        let width = CGFloat(crop.width)
        let height = CGFloat(crop.height)
        return (request.results ?? []).compactMap { observation in
            guard let candidate = observation.topCandidates(1).first else { return nil }
            // Vision の boundingBox は切り出し画像に対する正規化座標（左下原点）。
            let box = observation.boundingBox
            return VisibleText.RecognizedLine(
                text: candidate.string,
                rect: RectValue(
                    x: clamped.x + box.minX * width,
                    y: clamped.y + (1 - box.maxY) * height,
                    width: box.width * width,
                    height: box.height * height
                ),
                confidence: Double(candidate.confidence)
            )
        }
    }
}
