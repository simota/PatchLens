import Foundation
import CoreGraphics

/// 画像座標系（原点=画像左上、単位=実ピクセル）の矩形。
/// View 座標との変換は `CoordinateMapper` に集約する。
struct RectValue: Codable, Equatable {
    var x: CGFloat
    var y: CGFloat
    var width: CGFloat
    var height: CGFloat

    /// 面積を持つ重なりがある場合に true を返す。
    /// 境界の接触のみ（辺/角）は false とする。
    /// CGRect.intersects は境界接触で true を返すため、交差矩形の幅・高さが両方 > 0 かで判定する。
    func overlaps(_ other: RectValue) -> Bool {
        let ax2 = x + width,  ay2 = y + height
        let bx2 = other.x + other.width, by2 = other.y + other.height
        let ix = max(x, other.x), iy = max(y, other.y)
        let ix2 = min(ax2, bx2),  iy2 = min(ay2, by2)
        return (ix2 - ix) > 0 && (iy2 - iy) > 0
    }
}

struct PointValue: Codable, Equatable {
    var x: CGFloat
    var y: CGFloat
}

// JSON の有限数でも 1e300 等は Int に変換できない。画像座標は UI / Markdown で
// ピクセル整数へ丸めるため、壊れた座標を表示する前にデコードの失敗として扱う。
private func isRepresentablePixelCoordinate(_ value: CGFloat) -> Bool {
    value.isFinite && Int(exactly: Double(value).rounded()) != nil
}

extension RectValue {
    private enum CodingKeys: String, CodingKey { case x, y, width, height }

    /// 保存・読み込みできる矩形か（デコード時の検証と同じ規則）。
    /// 編集経路で受け付ける値もこれを満たさないと、出力のピクセル整数化と次回の読み込みが失敗する。
    var isPersistable: Bool {
        width >= 0 && height >= 0
            && [x, y, width, height, x + width, y + height].allSatisfy(isRepresentablePixelCoordinate)
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(x: try c.decode(CGFloat.self, forKey: .x),
                  y: try c.decode(CGFloat.self, forKey: .y),
                  width: try c.decode(CGFloat.self, forKey: .width),
                  height: try c.decode(CGFloat.self, forKey: .height))
        guard isPersistable else {
            throw DecodingError.dataCorrupted(.init(
                codingPath: decoder.codingPath,
                debugDescription: "Rectangle coordinates must be representable pixel values with nonnegative dimensions."
            ))
        }
    }
}

extension PointValue {
    private enum CodingKeys: String, CodingKey { case x, y }

    /// 保存・読み込みできる点か（デコード時の検証と同じ規則）。
    var isPersistable: Bool {
        isRepresentablePixelCoordinate(x) && isRepresentablePixelCoordinate(y)
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(x: try c.decode(CGFloat.self, forKey: .x),
                  y: try c.decode(CGFloat.self, forKey: .y))
        guard isPersistable else {
            throw DecodingError.dataCorrupted(.init(
                codingPath: decoder.codingPath,
                debugDescription: "Point coordinates must be representable pixel values."
            ))
        }
    }
}

struct Callout: Codable, Equatable {
    var labelPosition: PointValue
    var arrowStart: PointValue
    var arrowEnd: PointValue
}

/// 移動先をピクセルでなくレイアウト関係で指定する（docs/spec/07 案C）。
/// `destinationRect` の代替または補足。LLM はコードで作業するため関係指定の方が頑健なことがある。
struct DestinationAnchor: Codable, Equatable {
    /// 移動先の配置関係。schema の placement enum と raw 値を一致させる。
    enum Placement: String, Codable {
        case insideStart = "inside-start"
        case insideCenter = "inside-center"
        case insideEnd = "inside-end"
        case above
        case below
        case before
        case after
        case topLeft = "top-left"
        case topRight = "top-right"
        case bottomLeft = "bottom-left"
        case bottomRight = "bottom-right"
        case center
    }

    /// 移動先となる要素／領域名（例: "header", "right sidebar", "A2"）。
    var relativeTo: String
    var placement: Placement
}

/// 移動の変位（画像ピクセル）。dx>0=右, dy>0=下（docs/spec/07）。
/// `destinationRect` があれば中心差分から導出する、描画／Markdown 用の値。
struct MoveDelta: Codable, Equatable {
    var dx: CGFloat
    var dy: CGFloat
}

extension MoveDelta {
    /// 変位の 1 成分を整数に丸め、符号付きで表す（`+12` / `-3` / `+0`）。
    /// キャンバスのバッジ、`annotated.png`、`human_summary.md` が同じ表記を使う。
    /// 値は decode 時に `isRepresentablePixelCoordinate` で検査済みのため、Int への変換で trap しない。
    static func signedText(_ value: CGFloat) -> String {
        let v = Int(value.rounded())
        return v >= 0 ? "+\(v)" : "\(v)"
    }

    private enum CodingKeys: String, CodingKey { case dx, dy }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(dx: try c.decode(CGFloat.self, forKey: .dx),
                  dy: try c.decode(CGFloat.self, forKey: .dy))
        guard isRepresentablePixelCoordinate(dx), isRepresentablePixelCoordinate(dy) else {
            throw DecodingError.dataCorrupted(.init(
                codingPath: decoder.codingPath,
                debugDescription: "Move deltas must be representable pixel values."
            ))
        }
    }
}

/// 数値プロパティの変更を構造化して保持する（例: padding 8px→16px）。
/// 注釈 type を問わず使用可（spacing/style/resize など）。
struct NumericDelta: Codable, Equatable {
    /// 変更対象のプロパティ名（例: "padding", "font-size", "border-radius"）。
    var property: String
    /// 変更前の値。
    var beforeValue: Double
    /// 変更後の値。
    var afterValue: Double
    /// 単位（例: "px", "pt", "%"）。空文字列は単位なし。
    var unit: String
}

/// `type=behavior` の振る舞い／インタラクション意図を構造化して保持する（docs/spec/07）。
/// 視覚変更ではなく「どのイベントで・どの条件のとき・何が起きるか」を LLM 可読に渡す。
/// 純粋なアプリ全体ロジック設計はスコープ外（自由文 `note` に委ねる）。
struct BehaviorSpec: Codable, Equatable {
    /// 振る舞いを起動するイベント。schema の trigger enum と raw 値を一致させる。
    enum Trigger: String, Codable, CaseIterable {
        case load
        case click
        case hover
        case focus
        case blur
        case submit
        case change
    }

    /// 起動イベント。
    var trigger: Trigger
    /// 振る舞いが成立する条件（例: "form invalid", "list empty"）。任意。
    var condition: String?
    /// 起きる結果（例: "disable button + show inline error", "show spinner"）。
    var action: String
}
