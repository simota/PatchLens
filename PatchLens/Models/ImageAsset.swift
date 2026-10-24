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
    /// single / beforeAfter モードでは nil。旧プロジェクト互換のため optional（欠落時 nil 復元）。
    var variant: VariantRef?

    /// 画像が欠落している場合も、この寸法を CGSize 経由で出力の Int へ戻す。
    /// Int.max は Double 化すると 2^63 へ丸まるため、整数として読めてもその往復は安全でない。
    var hasValidPixelDimensions: Bool {
        width > 0 && height > 0
            && Int(exactly: Double(width)) != nil && Int(exactly: Double(height)) != nil
    }
}

extension ImageAsset {
    private enum CodingKeys: String, CodingKey {
        case id, role, path, width, height, scale, alignmentOffset, variant
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(id: try c.decode(String.self, forKey: .id),
                  role: try c.decode(Role.self, forKey: .role),
                  path: try c.decode(String.self, forKey: .path),
                  width: try c.decode(Int.self, forKey: .width),
                  height: try c.decode(Int.self, forKey: .height),
                  scale: try c.decode(Double.self, forKey: .scale),
                  alignmentOffset: try c.decodeIfPresent(PointValue.self, forKey: .alignmentOffset),
                  variant: try c.decodeIfPresent(VariantRef.self, forKey: .variant))
        guard hasValidPixelDimensions else {
            throw DecodingError.dataCorrupted(.init(
                codingPath: decoder.codingPath,
                debugDescription: "Image dimensions must be positive pixel counts representable after image-coordinate conversion."
            ))
        }
        // schema は scale >= 1（取り込みは 1x/2x/3x）。0 や負値は manifest.json の image.scale へ
        // そのまま出て、論理座標へ割り戻すエージェントにゼロ除算や反転を起こさせる。
        guard scale.isFinite, scale >= 1 else {
            throw DecodingError.dataCorrupted(.init(
                codingPath: decoder.codingPath,
                debugDescription: "Image scale must be a finite number of at least 1."
            ))
        }
    }
}
