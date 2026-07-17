import Foundation

/// DiffEngine が抽出する差分候補。ユーザーが確定したものだけが出力対象になる。
struct DiffGroup: Codable, Identifiable, Equatable {
    var id: String
    var status: AnnotationStatus
    var beforeRect: RectValue?
    var afterRect: RectValue?
    var diffPixels: Int
    var classification: String
    var confidence: Double
}
