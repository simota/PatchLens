import Foundation

/// 2つの注釈間の関係述語。constraint(do-not-change)の対概念 = "do-relate"（docs/spec/07）。
enum RelationKind: String, Codable, CaseIterable {
    case align          // エッジ/中心を揃える（axis を伴う）
    case equalSpacing   // 間隔を等しくする
    case matchSize      // サイズを合わせる
    case sameStyle      // スタイルを揃える
    case keepRatio      // 比率を保つ

    /// Inspector / ツールバーの選択肢に出す表示名（rawValue は保存・出力用の識別子）。
    var displayName: String {
        switch self {
        case .align:        return "Align"
        case .equalSpacing: return "Equal Spacing"
        case .matchSize:    return "Match Size"
        case .sameStyle:    return "Same Style"
        case .keepRatio:    return "Keep Ratio"
        }
    }
}

/// align 時の基準軸。
enum RelationAxis: String, Codable, CaseIterable {
    case top, bottom, left, right, horizontalCenter, verticalCenter

    /// Inspector の選択肢に出す表示名。
    var displayName: String {
        switch self {
        case .top:              return "Top"
        case .bottom:           return "Bottom"
        case .left:             return "Left"
        case .right:            return "Right"
        case .horizontalCenter: return "Horizontal Center"
        case .verticalCenter:   return "Vertical Center"
        }
    }
}

/// 注釈ID(from)を基準に注釈ID(to)へ関係を課す構造化リレーション。
/// 画像には焼き込まず、annotations.json / instructions.md に展開する（single source of truth）。
struct Relation: Codable, Identifiable, Equatable {
    var id: String          // "R1", "R2"…
    var from: String        // 基準となる注釈ID（A1 等）
    var to: String          // 関係を課される注釈ID
    var kind: RelationKind
    var axis: RelationAxis? // kind == .align のときのみ意味を持つ
    var note: String?       // 任意の補足
    /// 具体的な目標値（自由記述）。px 値（"24px"）またはデザイントークン名（"space.400"）を許容する。
    /// 任意。合成 Codable が旧 JSON（value 欠落）を nil として復元するため、後方互換のための個別 init は不要。
    var value: String?

    init(id: String, from: String, to: String, kind: RelationKind, axis: RelationAxis? = nil, note: String? = nil, value: String? = nil) {
        self.id = id; self.from = from; self.to = to; self.kind = kind; self.axis = axis; self.note = note; self.value = value
    }
}

extension Relation {
    /// instructions.md / インスペクタ用の人間可読な一文。エージェントが一意に解釈できる命令形にする。
    /// `value`（目標値）が非空なら末尾に " (target: …)" を付与し、具体値をエージェントへ伝える。
    /// 内部 ID（`from`/`to`）をそのまま埋め込む素の版。表示・エクスポートには
    /// `humanInstruction(labels:)` を使い、表示ラベル（`A1..An`）へ写像する。
    var humanInstruction: String {
        humanInstruction(labelFor: { $0 })
    }

    /// 表示ラベルへ写像した人間可読な一文。`from`/`to`（内部 ID）を `labels` で表示ラベルに変換する。
    func humanInstruction(labels: [String: String]) -> String {
        humanInstruction(labelFor: { labels[$0] ?? $0 })
    }

    private func humanInstruction(labelFor: (String) -> String) -> String {
        let from = labelFor(self.from)
        let to = labelFor(self.to)
        let base: String
        switch kind {
        case .align:
            let edge = (axis ?? .top).rawValue
            base = "Align \(to) to \(from) on the \(edge) edge"
        case .equalSpacing:
            base = "Make \(to) use the same spacing as \(from)"
        case .matchSize:
            base = "Match the size of \(to) to \(from)"
        case .sameStyle:
            base = "Give \(to) the same style as \(from)"
        case .keepRatio:
            base = "Keep the size ratio between \(from) and \(to)"
        }
        if let value, !value.isEmpty {
            return "\(base) (target: \(value))"
        }
        return base
    }
}
