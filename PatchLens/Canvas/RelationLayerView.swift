import SwiftUI

/// Relation（注釈間の関係）を線コネクタとしてキャンバスに可視化するレイヤー。
/// インスペクタに一覧されるだけで画面上は不可視だった関係を、from→to の細い破線で描く（demand R-1）。
///
/// - アンカーは各注釈の矩形中心（AnnotationLayerView と同じ targetRect ?? afterRect ?? beforeRect の
///   フォールバックで決定し、CoordinateMapper で View 座標へ変換する）。
/// - 色は関係用シアン（`BadgeStyle.color(0x0EA5E9)`）。青の arrow 注釈・紫の constraint と視覚的に区別する。
/// - 端点が解決できない dangling な関係は描かない（クラッシュさせない）。
/// - `selectedAnnotationID` が from / to のいずれかに一致する関係は強調（太く・不透明・実線）、
///   それ以外は控えめ（細く・破線・低不透明）に描き、選択注釈に紐づく関係を見分けられるようにする。
/// - 純粋オーバーレイのためヒットテストは透過し、キャンバスのジェスチャを奪わない。
struct RelationLayerView: View {
    @EnvironmentObject private var viewModel: ProjectViewModel
    let mapper: CoordinateMapper
    /// このレイヤーが属するパネルの役割。beforeAfter パネルでは、そのパネルに矩形を持つ
    /// 注釈同士の関係のみ描く（座標系はパネルごとに独立しているため混ぜない）。
    let rectRole: AnnotationRectRole

    /// 関係シアン（書き出し・インスペクタと共有する関係色）。
    private static let relationColor = Color(cgColor: BadgeStyle.color(0x0EA5E9))

    init(mapper: CoordinateMapper = CoordinateMapper(), rectRole: AnnotationRectRole = .target) {
        self.mapper = mapper
        self.rectRole = rectRole
    }

    var body: some View {
        ZStack(alignment: .topLeading) {
            // 両端点が現存する注釈に解決できる関係だけを描画する（dangling は skip）。
            ForEach(resolvedConnectors) { connector in
                connectorView(connector)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .allowsHitTesting(false)
    }

    // MARK: - 端点解決

    /// 描画可能な（両端点が解決できる）コネクタの集合。View 座標のアンカーまで含めて確定させる。
    private var resolvedConnectors: [Connector] {
        // export / ReadabilityDiagnostics と同じ「両端が confirmed」の定義に揃える。
        // 未確定（candidate/ignored）端点のコネクタを描いて出力で消えると、画面と成果物が食い違う。
        let annotationsByID = Dictionary(
            viewModel.project.annotations.filter { $0.status == .confirmed }.map { ($0.id, $0) },
            uniquingKeysWith: { first, _ in first }
        )
        let selectedID = viewModel.selectedAnnotationID

        return viewModel.project.relations.compactMap { relation -> Connector? in
            guard
                let fromAnnotation = annotationsByID[relation.from],
                let toAnnotation = annotationsByID[relation.to],
                let fromAnchor = anchor(for: fromAnnotation),
                let toAnchor = anchor(for: toAnnotation)
            else {
                return nil
            }
            let isEmphasized = selectedID == relation.from || selectedID == relation.to
            return Connector(
                relation: relation,
                from: fromAnchor,
                to: toAnchor,
                isEmphasized: isEmphasized
            )
        }
    }

    /// 注釈のアンカー（矩形中心、View 座標）。役割に応じた rect を使い、
    /// target では AnnotationLayerView と同じフォールバック連鎖を使う。
    private func anchor(for annotation: Annotation) -> CGPoint? {
        let rect: RectValue?
        switch rectRole {
        case .target: rect = annotation.targetRect ?? annotation.afterRect ?? annotation.beforeRect
        case .before: rect = annotation.beforeRect
        case .after: rect = annotation.afterRect
        case .variant(let key):
            rect = annotation.variantRects?.first(where: { $0.variantKey == key })?.rect
        }
        guard let rect else { return nil }
        let viewRect = mapper.imageToView(rect)
        return CGPoint(x: viewRect.midX, y: viewRect.midY)
    }

    // MARK: - 描画

    @ViewBuilder
    private func connectorView(_ connector: Connector) -> some View {
        let emphasized = connector.isEmphasized

        // 線本体: 強調時は太い実線・不透明、非強調時は細い破線・低不透明で控えめにする。
        ArrowShaft(start: connector.from, end: connector.to)
            .stroke(
                Self.relationColor.opacity(emphasized ? 1.0 : 0.55),
                style: StrokeStyle(
                    lineWidth: emphasized ? 3 : 1.5,
                    lineCap: .round,
                    dash: emphasized ? [] : [6, 4]
                )
            )

        // 方向キュー: to 端に塗りドットを置き、from→to の向きを明示する。
        Circle()
            .fill(Self.relationColor.opacity(emphasized ? 1.0 : 0.7))
            .frame(width: emphasized ? 9 : 7, height: emphasized ? 9 : 7)
            .position(connector.to)

        // 中点ラベル "R1: align top" 等。既存バッジに倣い、小さな等幅キャプションを薄い chip に載せる。
        relationLabel(connector)
            .position(connector.midpoint)
    }

    private func relationLabel(_ connector: Connector) -> some View {
        Text("\(connector.relation.id): \(shortLabel(for: connector.relation))")
            .font(.system(size: 11, weight: .semibold, design: .monospaced))
            .foregroundStyle(Self.relationColor)
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(
                RoundedRectangle(cornerRadius: 5)
                    .fill(.white.opacity(connector.isEmphasized ? 0.95 : 0.85))
                    .overlay(
                        RoundedRectangle(cornerRadius: 5)
                            .stroke(Self.relationColor, lineWidth: connector.isEmphasized ? 1.5 : 1)
                    )
            )
            .opacity(connector.isEmphasized ? 1.0 : 0.85)
            .shadow(color: .black.opacity(0.20), radius: 2, x: 0, y: 1)
    }

    /// kind（align のときは axis も）から短いラベルを導出する。例: "align top", "matchSize"。
    private func shortLabel(for relation: Relation) -> String {
        switch relation.kind {
        case .align:
            return "align \((relation.axis ?? .top).rawValue)"
        case .equalSpacing:
            return "equalSpacing"
        case .matchSize:
            return "matchSize"
        case .sameStyle:
            return "sameStyle"
        case .keepRatio:
            return "keepRatio"
        }
    }
}

/// 描画確定済みのコネクタ。両端点アンカー（View 座標）と強調フラグまで含めて保持する。
private struct Connector: Identifiable {
    let relation: Relation
    let from: CGPoint
    let to: CGPoint
    let isEmphasized: Bool

    var id: String { relation.id }
    var midpoint: CGPoint { CGPoint(x: (from.x + to.x) / 2, y: (from.y + to.y) / 2) }
}
