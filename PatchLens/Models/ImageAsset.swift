import Foundation

/// variants モード（docs/spec/16）の 1 パネルが属するプラットフォーム軸の識別子。
/// `key` は注釈の `variantRects[].variantKey` から参照される安定キー、`label` は出力表示名。
struct VariantRef: Codable, Equatable {
    var key: String
    var label: String
}

struct ImageAsset: Codable, Identifiable, Equatable {
    enum Role: String, Codable {
        case source
        case before
        case after
    }

    var id: String
    var role: Role
    var path: String
    var width: Int
    var height: Int
    var scale: Double
    var alignmentOffset: PointValue?
    /// variants モードでこの画像が属するプラットフォーム（Web / App 等）。
    /// single / beforeAfter モードでは nil。旧プロジェクト互換のため optional（合成 Codable が欠落時 nil 復元）。
    var variant: VariantRef?
}
