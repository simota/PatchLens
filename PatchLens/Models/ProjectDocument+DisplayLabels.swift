import Foundation

// MARK: - 注釈の表示ラベル（docs/spec/07）
//
// 内部 ID（`annotation.id` = `annotationSeq` 由来の安定キー）は、削除・undo しても番号を
// 再利用しない不変の参照キーであり、zoomInset / relation / verdict などの相互参照に使う（F6）。
// 一方、ユーザーに見せる「番号」とエクスポート成果物（instructions.md / annotations.json /
// annotated.png / manifest.json …）に焼き込む番号は、`annotations` の配列順（作成順）から
// 導出する 1 始まりの表示ラベル `A1..An` を使う。
//
// これにより:
//   - 注釈を削除すると後続が繰り上がり、欠番や「A2 始まり」が起きない。
//   - 編集中は常に振り直され、エクスポート成果物は静的なのでその時点の番号で固定される。
//   - キャンバスのバッジ・Inspector・ChangeList・各エクスポートが同一のラベルを共有する
//     （`A3` はどこでも `A3`）。
extension ProjectDocument {
    /// 内部 ID → 表示ラベル（`A1..An`）の写像。`annotations` の配列順で 1 始まりに割り当てる。
    /// candidate / ignored を含む全注釈に付番する（キャンバスは draft も表示するため、
    /// 編集 UI とエクスポートでラベルが食い違わないよう全注釈を一貫して採番する）。
    var annotationDisplayLabels: [Annotation.ID: String] {
        var map: [Annotation.ID: String] = [:]
        map.reserveCapacity(annotations.count)
        for (index, annotation) in annotations.enumerated() {
            map[annotation.id] = Self.annotationDisplayLabel(atIndex: index)
        }
        return map
    }

    /// `annotations[index]` の表示ラベル。写像と単発参照が同じ書式を使うための唯一の定義。
    private static func annotationDisplayLabel(atIndex index: Int) -> String {
        "A\(index + 1)"
    }

    /// 単一注釈の表示ラベル。未登録 ID（削除済み注釈への参照など）は `"<内部ID> (removed)"` を返す。
    /// 内部 ID（`A<seq>`）は表示ラベル（`A<index+1>`）と同じ書式のため、内部 ID を素通しすると
    /// 削除済み注釈の参照（roundHistory.residualIDs など）が生存注釈の表示ラベルと衝突し、
    /// instructions.md で LLM が別注釈と誤読する。衝突しない形に変換して区別する。
    ///
    /// キャンバスのバッジや一覧の行ごとに呼ばれるため、全注釈分の辞書は作らず配列を走査する。
    /// 辞書は同じ ID が重複すると後の注釈で上書きされるので、後ろから探して同じラベルを返す。
    func annotationDisplayLabel(for id: Annotation.ID) -> String {
        guard let index = annotations.lastIndex(where: { $0.id == id }) else { return "\(id) (removed)" }
        return Self.annotationDisplayLabel(atIndex: index)
    }

    /// variant キー（v1/v2…）→ ユーザー設定ラベルの写像。Correspondence のエンドポイント表示や
    /// "Applies to:" 行で、内部キーの代わりにユーザーが設定した variant ラベルを使うために引く。
    var variantLabelsByKey: [String: String] {
        var map: [String: String] = [:]
        for image in images {
            if let variant = image.variant {
                map[variant.key] = variant.label
            }
        }
        return map
    }
}
