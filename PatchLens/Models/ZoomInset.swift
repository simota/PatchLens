import Foundation

/// variants モード（docs/spec/16）の拡大インセット 1 版分。`beforeCropRect`/`afterCropRect` の代替。
struct VariantCropRect: Codable, Equatable {
    var variantKey: String
    var cropRect: RectValue
}

struct ZoomInset: Codable, Identifiable, Equatable {
    var id: String
    var annotationId: String
    var title: String
    var beforeCropRect: RectValue?
    var afterCropRect: RectValue?
    /// variants モードの版ごと拡大領域（docs/spec/16）。single/beforeAfter では nil。
    /// 合成 Codable のため optional は欠落時 nil 復元され後方互換。
    var variantCropRects: [VariantCropRect]?
    var magnification: Double
    var caption: String?
}
