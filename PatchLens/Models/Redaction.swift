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
    /// マスクを適用する画像（docs/spec/07）。before/after・variants では、マスクを描いたパネルの
    /// 画像だけを指す（`role=before|after` / `variant=<key>`）。nil はプロジェクトの全画像へ適用する
    /// （single モードの既定、および画像指定を持たない旧プロジェクトの互換）。
    /// nil のときは project.json へキーを書かないため、single の保存内容は従来と同一。
    var imageRef: ImageRef?

    /// このマスクが `asset` の書き出し画像へ焼き込まれるか。画像指定の無いマスクは全画像へ適用する。
    func applies(to asset: ImageAsset) -> Bool {
        guard let imageRef else { return true }
        switch imageRef.kind {
        case .variant:
            return asset.variant?.key == imageRef.value
        case .role:
            return asset.variant == nil && asset.role.rawValue == imageRef.value
        }
    }

    /// このマスクを `panel`（キャンバスのパネルが表す画像）に表示・ヒットさせるか。
    /// `panel == nil`（single のキャンバス）は全マスクを表示する。
    func isVisible(onPanel panel: ImageRef?) -> Bool {
        guard let panel, let imageRef else { return true }
        return imageRef == panel
    }
}

extension ProjectDocument {
    /// `asset` の書き出し画像へ焼き込むマスク。asset が不明（nil）のときは取りこぼしを避けて全マスクを返す。
    /// 適用先がプロジェクトのどの画像にも当たらないマスク（手で編集された project.json 等）も全画像へ適用する。
    /// single のキャンバスはそうしたマスクも表示するため、書き出しだけ素通しにすると「隠れて見えるのに出力では隠れない」になる。
    func redactionsApplying(to asset: ImageAsset?) -> [Redaction] {
        guard let asset else { return redactions }
        return redactions.filter { redaction in
            redaction.applies(to: asset) || !images.contains(where: { redaction.applies(to: $0) })
        }
    }
}

/// マスク方式。MVP は `.blur`（ガウシアンブラー）のみ。
enum RedactionStyle: String, Codable, CaseIterable {
    case blur
}
