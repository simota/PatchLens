import SwiftUI

/// 注釈が参照する矩形の役割。`single` モードは `targetRect`、`beforeAfter` モードは
/// before/after パネルでそれぞれ `beforeRect` / `afterRect` を描画する（docs/spec/06）。
/// variants モードは `.variant(key:)` でパネルの variantKey を指定し `variantRects` から検索する（docs/spec/16）。
enum AnnotationRectRole: Equatable {
    case target
    case before
    case after
    /// variants モードのパネル識別子（variantKey）。
    case variant(key: String)

    /// このパネル固有の意味色（BEFORE=青 / AFTER=緑、書き出し側と共有）。
    /// `nil` のときは注釈ごとの優先度／constraint 色（`BadgeStyle.fillColor`）を使う。
    var overrideColor: CGColor? {
        switch self {
        case .target: return nil
        case .before: return BadgeStyle.color(0x2563EB)
        case .after: return BadgeStyle.color(0x22C55E)
        case .variant: return nil
        }
    }
}

/// 注釈（対象矩形 + ID バッジ）を描画するレイヤー。
/// 色は意味の補助に過ぎず、視認性のため必ず ID テキストを併記する（docs/spec/05）。
struct AnnotationLayerView: View {
    @EnvironmentObject private var viewModel: ProjectViewModel
    let mapper: CoordinateMapper
    /// 描画対象の矩形役割。既定は single モードの `targetRect`。
    let rectRole: AnnotationRectRole

    init(mapper: CoordinateMapper = CoordinateMapper(), rectRole: AnnotationRectRole = .target) {
        self.mapper = mapper
        self.rectRole = rectRole
    }

    var body: some View {
        ZStack(alignment: .topLeading) {
            // ignored も編集用の診断オーバーレイとして残す。ExportRenderer は confirmed のみを
            // 描画するため、ここでの可視化が最終成果物へ混入することはない。
            ForEach(viewModel.project.annotations) { annotation in
                switch annotation.shape {
                case .rect:
                    // move 注釈（移動元 + 移動先 ghost + 方向矢印）は、destinationRect が
                    // このパネルの座標空間に載っているときだけ専用描画する（destination は
                    // 注釈に 1 組しかなく、他パネルへ描くと無関係な位置に着地するため）。
                    // それ以外のパネルでは source rect を通常矩形として描く。
                    if viewModel.moveDestinationApplies(to: annotation, for: rectRole) {
                        moveAnnotation(annotation)
                    } else {
                        rectAnnotation(annotation)
                    }
                case .arrow:
                    arrowAnnotation(annotation)
                case .text:
                    textAnnotation(annotation)
                case .freehand:
                    freehandAnnotation(annotation)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .allowsHitTesting(false)
    }

    /// このパネルで注釈が描画に使う矩形（役割に応じて選択）。
    private func rect(for annotation: Annotation) -> RectValue? {
        switch rectRole {
        case .target: return annotation.targetRect
        case .before: return annotation.beforeRect
        case .after: return annotation.afterRect
        case .variant(let key):
            // variants モード: variantRects からこのパネルに対応する rect を探す。
            return annotation.variantRects?.first(where: { $0.variantKey == key })?.rect
        }
    }

    @ViewBuilder
    private func rectAnnotation(_ annotation: Annotation) -> some View {
        if let rect = rect(for: annotation) {
            let viewRect = mapper.imageToView(rect)
            Rectangle()
                .stroke(fillColor(annotation), style: strokeStyle(for: annotation))
                .background(Rectangle().fill(fillColor(annotation).opacity(0.15)))
                .frame(width: viewRect.width, height: viewRect.height)
                .position(x: viewRect.midX, y: viewRect.midY)

            positionedBadge(for: annotation, outside: viewRect)
        }
    }

    /// move 注釈: 移動元（実線）+ 移動先 ghost（破線・同寸）+ 中心を結ぶ方向矢印 + Δ ラベル。
    /// 色は補助で、矢印の向きとラベルで意味を成立させる（docs/spec/05）。
    @ViewBuilder
    private func moveAnnotation(_ annotation: Annotation) -> some View {
        if let source = rect(for: annotation), let dest = annotation.destinationRect {
            let s = mapper.imageToView(source)
            let d = mapper.imageToView(dest)
            let color = fillColor(annotation)
            let sCenter = CGPoint(x: s.midX, y: s.midY)
            let dCenter = CGPoint(x: d.midX, y: d.midY)

            // 移動元: 実線 + 塗り薄め。
            Rectangle()
                .stroke(color, style: strokeStyle(for: annotation))
                .background(Rectangle().fill(color.opacity(0.15)))
                .frame(width: s.width, height: s.height)
                .position(x: s.midX, y: s.midY)

            // 移動先: ghost（破線 + ハッチ風の薄塗り）。
            Rectangle()
                .stroke(color, style: StrokeStyle(lineWidth: 3, dash: [6, 4]))
                .background(Rectangle().fill(color.opacity(0.10)))
                .frame(width: d.width, height: d.height)
                .position(x: d.midX, y: d.midY)

            // 方向矢印（白ハロー → 本体色の 2 パス）。
            ArrowShaft(start: sCenter, end: dCenter)
                .stroke(.white.opacity(0.70), style: StrokeStyle(lineWidth: 5, lineCap: .round))
            ArrowHead(start: sCenter, end: dCenter, length: 14, angle: 28)
                .fill(.white.opacity(0.70))
            ArrowShaft(start: sCenter, end: dCenter)
                .stroke(color, style: lineStrokeStyle(for: annotation, width: 3))
            ArrowHead(start: sCenter, end: dCenter, length: 14, angle: 28)
                .fill(color)

            // Δ ラベル（矢印中点）。
            if let delta = annotation.moveDelta {
                deltaLabel(delta)
                    .position(x: (sCenter.x + dCenter.x) / 2, y: (sCenter.y + dCenter.y) / 2)
            }

            // バッジ: 移動元 `A5` / 移動先 `A5→`。
            positionedBadge(for: annotation, outside: s)
            positionedDestinationBadge(for: annotation, outside: d)
        }
    }

    private func deltaLabel(_ delta: MoveDelta) -> some View {
        Text("Δ \(signed(delta.dx)), \(signed(delta.dy))")
            .font(.system(size: 12, weight: .semibold, design: .monospaced))
            .foregroundStyle(Color(cgColor: BadgeStyle.color(0x0F172A)))
            .padding(.horizontal, 6)
            .padding(.vertical, 3)
            .background(
                RoundedRectangle(cornerRadius: 6)
                    .fill(.white.opacity(0.92))
            )
            .shadow(color: .black.opacity(0.25), radius: 3, x: 0, y: 1)
    }

    private func signed(_ value: CGFloat) -> String {
        let v = Int(value.rounded())
        return v >= 0 ? "+\(v)" : "\(v)"
    }

    private func destinationBadge(for annotation: Annotation) -> some View {
        Text("\(annotation.status.canvasGlyph) \(viewModel.project.annotationDisplayLabel(for: annotation.id))→")
            .font(.system(size: 14, weight: .bold, design: .monospaced))
            .foregroundStyle(Color(cgColor: BadgeStyle.textColor(on: badgeBackgroundColor(annotation))))
            .padding(.horizontal, 7)
            .padding(.vertical, 4)
            .frame(minHeight: 22)
            .background(
                RoundedRectangle(cornerRadius: 6)
                    .fill(Color(cgColor: badgeBackgroundColor(annotation)))
                    .overlay(
                        RoundedRectangle(cornerRadius: 6)
                            .stroke(.white, style: StrokeStyle(lineWidth: 1.5, dash: [3, 2]))
                    )
            )
            .shadow(color: .black.opacity(0.35), radius: 3, x: 0, y: 1)
    }

    @ViewBuilder
    private func arrowAnnotation(_ annotation: Annotation) -> some View {
        // arrow は単一座標（callout）のみを持つため target 役割（single モード）でのみ描画する。
        // variants モードでは variantRects を使うため arrow は非表示にする。
        if isVariantRole {
            EmptyView()
        } else if rectRole == .target, let callout = annotation.callout {
            let start = mapper.imageToView(zeroRect(callout.arrowStart)).origin
            let end = mapper.imageToView(zeroRect(callout.arrowEnd)).origin
            // 白ハロー（下）→ 本体色（上）の 2 パスで視認性を確保。
            ArrowShaft(start: start, end: end)
                .stroke(.white.opacity(0.70), style: StrokeStyle(lineWidth: 5, lineCap: .round))
            ArrowHead(start: start, end: end, length: 14, angle: 28)
                .fill(.white.opacity(0.70))
            ArrowShaft(start: start, end: end)
                .stroke(fillColor(annotation), style: lineStrokeStyle(for: annotation, width: 3))
            ArrowHead(start: start, end: end, length: 14, angle: 28)
                .fill(fillColor(annotation))

            positionedBadge(for: annotation, outside: CGRect(origin: start, size: .zero))
        }
    }

    @ViewBuilder
    private func freehandAnnotation(_ annotation: Annotation) -> some View {
        // freehand は pathPoints（単一座標系）のみを持つため target 役割（single モード）でのみ描画する。
        // variants パネルでは variantRects を使うため非表示にする（arrow/text と同方針）。
        if isVariantRole {
            EmptyView()
        } else if rectRole == .target, let pts = annotation.pathPoints, pts.count >= 2 {
            let viewPoints = pts.map { mapper.imageToView(zeroRect($0)).origin }
            // 白ハロー（下）→ 本体色（上）の 2 パスで視認性を確保（arrow と統一）。
            FreehandPath(points: viewPoints)
                .stroke(.white.opacity(0.70), style: StrokeStyle(lineWidth: 6, lineCap: .round, lineJoin: .round))
            FreehandPath(points: viewPoints)
                .stroke(fillColor(annotation), style: lineStrokeStyle(for: annotation, width: 4))

            // バッジはヒットテスト（annotationBadgeHitRects）と同じ targetRect（生点列 bbox）の
            // 左上角から配置する。間引き後 pathPoints の min だと、極値点が Douglas–Peucker で
            // 落ちたときに見えるバッジと当たり判定の位置がずれる。
            if let rect = annotation.targetRect {
                let origin = mapper.imageToView(rect).origin
                positionedBadge(for: annotation, outside: CGRect(origin: origin, size: .zero))
            }
        }
    }

    @ViewBuilder
    private func textAnnotation(_ annotation: Annotation) -> some View {
        // text ラベルも単一座標（targetRect）のみのため target 役割でのみ描画する。
        // variants モードでは rect が variantRects で管理されるため非表示にする。
        if isVariantRole {
            EmptyView()
        } else if rectRole == .target, let rect = annotation.targetRect {
            let origin = mapper.imageToView(rect).origin
            // instruction があるときだけテキストチップを描く（空ならバッジのみで位置を示す）。
            if !annotation.instruction.isEmpty {
                Text(annotation.instruction)
                    .font(.system(size: 15, weight: .medium))
                    .foregroundStyle(Color(cgColor: BadgeStyle.color(0x0F172A)))
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .frame(maxWidth: 280, alignment: .leading)
                    .background(
                        RoundedRectangle(cornerRadius: 10)
                            .fill(.white.opacity(0.92))
                            .overlay(
                                RoundedRectangle(cornerRadius: 10)
                                    .stroke(Color(cgColor: BadgeStyle.color(0x2563EB)), style: lineStrokeStyle(for: annotation, width: 1.5))
                            )
                    )
                    .shadow(color: .black.opacity(0.30), radius: 6, x: 0, y: 2)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                    .offset(x: origin.x + 4, y: origin.y + 4)
            }
            // 他形状と同じく必ず ID バッジを併記し、画像とテキスト指示を ID で同期させる（docs/spec/05）。
            positionedBadge(for: annotation, outside: CGRect(origin: origin, size: .zero))
        }
    }

    /// rectRole が variants パネル（.variant(key:)）かどうか。
    private var isVariantRole: Bool {
        if case .variant = rectRole { return true }
        return false
    }

    private func zeroRect(_ point: PointValue) -> RectValue {
        RectValue(x: point.x, y: point.y, width: 0, height: 0)
    }

    private func badge(for annotation: Annotation) -> some View {
        let isSelected = viewModel.selectedAnnotationID == annotation.id
        return Text("\(annotation.status.canvasGlyph) \(viewModel.project.annotationDisplayLabel(for: annotation.id))")
            .font(.system(size: 14, weight: .bold, design: .monospaced))
            .foregroundStyle(Color(cgColor: BadgeStyle.textColor(on: badgeBackgroundColor(annotation))))
            .padding(.horizontal, 7)
            .padding(.vertical, 4)
            .frame(minWidth: 28, minHeight: 22)
            .background(
                RoundedRectangle(cornerRadius: 6)
                    .fill(Color(cgColor: badgeBackgroundColor(annotation)))
                    .overlay(
                        RoundedRectangle(cornerRadius: 6)
                            .stroke(.white, lineWidth: 1.5)
                    )
            )
            .shadow(color: .black.opacity(0.35), radius: 3, x: 0, y: 1)
            .overlay(
                RoundedRectangle(cornerRadius: 6)
                    .stroke(strokeColor(annotation), lineWidth: isSelected ? 2 : 0)
            )
    }

    private func positionedBadge(for annotation: Annotation, outside targetRect: CGRect) -> some View {
        let label = "\(annotation.status.canvasGlyph) \(viewModel.project.annotationDisplayLabel(for: annotation.id))"
        let rect = BadgeLayout.outsideBadgeRect(
            target: targetRect,
            badgeSize: BadgeLayout.estimatedBadgeSize(for: label),
            gap: 4,
            bounds: BadgeLayout.nonNegativeBounds
        )
        return badge(for: annotation)
            .position(x: rect.midX, y: rect.midY)
    }

    private func positionedDestinationBadge(for annotation: Annotation, outside targetRect: CGRect) -> some View {
        let label = "\(annotation.status.canvasGlyph) \(viewModel.project.annotationDisplayLabel(for: annotation.id))→"
        let rect = BadgeLayout.outsideBadgeRect(
            target: targetRect,
            badgeSize: BadgeLayout.estimatedBadgeSize(for: label),
            gap: 4,
            bounds: BadgeLayout.nonNegativeBounds
        )
        return destinationBadge(for: annotation)
            .position(x: rect.midX, y: rect.midY)
    }

    /// 領域の半透明色と分離し、背景画像や外観に左右されない ID 文字のコントラストを保つ。
    private func badgeBackgroundColor(_ annotation: Annotation) -> CGColor {
        if annotation.status == .ignored { return BadgeStyle.color(0x6B7280) }
        return rectRole.overrideColor ?? BadgeStyle.fillColor(for: annotation)
    }

    private func fillColor(_ annotation: Annotation) -> Color {
        if annotation.status == .ignored { return .secondary }
        // before/after パネルでは意味色（青/緑）で上書き、single では注釈ごとの優先度色。
        return Color(cgColor: rectRole.overrideColor ?? BadgeStyle.fillColor(for: annotation))
    }

    private func strokeStyle(for annotation: Annotation) -> StrokeStyle {
        switch annotation.status {
        case .confirmed: return StrokeStyle(lineWidth: 4)
        case .candidate: return StrokeStyle(lineWidth: 3, dash: [7, 4])
        case .ignored:   return StrokeStyle(lineWidth: 3, dash: [2, 4])
        }
    }

    private func lineStrokeStyle(for annotation: Annotation, width: CGFloat) -> StrokeStyle {
        switch annotation.status {
        case .confirmed: return StrokeStyle(lineWidth: width, lineCap: .round, lineJoin: .round)
        case .candidate: return StrokeStyle(lineWidth: width, lineCap: .round, lineJoin: .round, dash: [7, 4])
        case .ignored: return StrokeStyle(lineWidth: width, lineCap: .round, lineJoin: .round, dash: [2, 4])
        }
    }

    private func strokeColor(_ annotation: Annotation) -> Color {
        Color(cgColor: BadgeStyle.strokeColor(for: annotation))
    }
}

/// 自由曲線（点列を結ぶ折れ線）。ドラッグ中プレビューと確定描画・書き出しで形状を共有する。
struct FreehandPath: Shape {
    let points: [CGPoint]

    func path(in rect: CGRect) -> Path {
        var path = Path()
        guard let first = points.first else { return path }
        path.move(to: first)
        for p in points.dropFirst() {
            path.addLine(to: p)
        }
        return path
    }
}

/// 矢印の軸（始点→終点の直線）。ドラッグプレビュー（`AnnotatedCanvasView`）と共有。
struct ArrowShaft: Shape {
    let start: CGPoint
    let end: CGPoint

    func path(in rect: CGRect) -> Path {
        var path = Path()
        path.move(to: start)
        path.addLine(to: end)
        return path
    }
}

/// 終点に置く塗りつぶし三角の矢じり。`length` は head の長さ、`angle` は開き角（度）。
/// ドラッグプレビュー（`AnnotatedCanvasView`）と共有。
struct ArrowHead: Shape {
    let start: CGPoint
    let end: CGPoint
    let length: CGFloat
    let angle: CGFloat

    func path(in rect: CGRect) -> Path {
        let dx = end.x - start.x
        let dy = end.y - start.y
        let theta = atan2(dy, dx)
        let a = angle * .pi / 180
        let p1 = CGPoint(
            x: end.x - length * cos(theta - a),
            y: end.y - length * sin(theta - a)
        )
        let p2 = CGPoint(
            x: end.x - length * cos(theta + a),
            y: end.y - length * sin(theta + a)
        )
        var path = Path()
        path.move(to: end)
        path.addLine(to: p1)
        path.addLine(to: p2)
        path.closeSubpath()
        return path
    }
}
