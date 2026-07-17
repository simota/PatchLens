import Foundation

/// 出力画像に適用する個人情報マスク領域（docs/spec/07）。注釈とは別レイヤーで、
/// instructions.md / annotations.json には出力されない（LLM への修正指示ではない）。
/// rect は Image Coordinate（原点=画像左上、単位=実ピクセル）。
/// エクスポートレンダラーがラスタライズ時にのみ適用する。ソース画像は書き換えない。
struct Redaction: Codable, Identifiable, Equatable {
    /// プロジェクト内一意の ID。プレフィックスは "M"（M1, M2 …）。
    /// A（Annotation）/ Z（ZoomInset）/ R（Relation）/ D（Directive）と衝突しない。
    var id: String
    /// マスク適用領域（Image Coordinate）。
    var rect: RectValue
    /// マスク方式。将来の拡張を見越した enum だが、現時点は `.blur` のみ。
    var style: RedactionStyle
    /// ガウシアンブラー半径（画像ピクセル単位）。既定値 12。
    var radius: Double
}

/// マスク方式。MVP は `.blur`（ガウシアンブラー）のみ。
enum RedactionStyle: String, Codable, CaseIterable {
    case blur
}
