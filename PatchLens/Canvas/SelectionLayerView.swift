import SwiftUI

/// 選択矩形のうちドラッグする角。反対角を固定して画像座標の矩形を更新する。
enum AnnotationResizeHandle: CaseIterable {
    case topLeft
    case topRight
    case bottomLeft
    case bottomRight

    var accessibilityLabel: String {
        switch self {
        case .topLeft: return "Resize from top left"
        case .topRight: return "Resize from top right"
        case .bottomLeft: return "Resize from bottom left"
        case .bottomRight: return "Resize from bottom right"
        }
    }
}

/// 選択中注釈のハンドル・選択枠を描画する最前面レイヤー。
/// `rectRole` でパネルが描画している矩形（target / before / after / variant）を選択枠に使う。
struct SelectionLayerView: View {
    private static let coordinateSpaceName = "annotationSelectionLayer"
    @EnvironmentObject private var viewModel: ProjectViewModel
    let mapper: CoordinateMapper
    /// このパネルの矩形役割。描画レイヤー（AnnotationLayerView）と同じ解決規則で選択枠を出す。
    let rectRole: AnnotationRectRole
    /// このパネルの画像範囲（Image Coordinate）。リサイズ結果を画像内へ収める。
    let imageBounds: CGRect?
    @State private var activeHandle: AnnotationResizeHandle?
    @State private var resizeStartRect: RectValue?

    init(
        mapper: CoordinateMapper = CoordinateMapper(),
        rectRole: AnnotationRectRole = .target,
        imageSize: CGSize? = nil
    ) {
        self.mapper = mapper
        self.rectRole = rectRole
        self.imageBounds = imageSize.map { CGRect(origin: .zero, size: $0) }
    }

    var body: some View {
        ZStack(alignment: .topLeading) {
            let selectedAnnotations = viewModel.project.annotations.filter {
                viewModel.selectedAnnotationIDs.contains($0.id) || $0.id == viewModel.selectedAnnotationID
            }
            ForEach(selectedAnnotations, id: \.id) { annotation in
                if let rect = selectedRect(for: annotation) {
                    let viewRect = mapper.imageToView(rect)
                    Rectangle()
                        .stroke(Color.accentColor, style: StrokeStyle(lineWidth: 2, dash: [3, 3]))
                        .frame(width: viewRect.width, height: viewRect.height)
                        .position(x: viewRect.midX, y: viewRect.midY)
                        .allowsHitTesting(false)

                    if annotation.id == viewModel.selectedAnnotationID {
                        // 選択領域から右ドック方向へ短い tether を出す
                        Path { path in
                            let start = CGPoint(x: viewRect.maxX, y: viewRect.midY)
                            path.move(to: start)
                            path.addLine(to: CGPoint(x: start.x + 24, y: start.y))
                        }
                        .stroke(Color.accentColor, style: StrokeStyle(lineWidth: 2, lineCap: .round))
                        .allowsHitTesting(false)

                        if canResize(annotation) {
                            ForEach(Array(AnnotationResizeHandle.allCases.enumerated()), id: \.offset) { _, handle in
                                resizeHandle(handle, in: viewRect, annotationID: annotation.id)
                            }
                        }
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .coordinateSpace(name: Self.coordinateSpaceName)
    }

    /// 選択注釈の矩形を返す（AnnotationLayerView.rect(for:) と同じ役割解決）。
    private func selectedRect(for annotation: Annotation) -> RectValue? {
        switch rectRole {
        case .target: return annotation.targetRect
        case .before: return annotation.beforeRect
        case .after: return annotation.afterRect
        case .variant(let key):
            return annotation.variantRects?.first(where: { $0.variantKey == key })?.rect
        }
    }

    private func canResize(_ annotation: Annotation) -> Bool {
        guard annotation.shape == .rect, imageBounds != nil else { return false }
        switch rectRole {
        case .target, .before, .after: return true
        case .variant: return false
        }
    }

    private func handlePosition(_ handle: AnnotationResizeHandle, in rect: CGRect) -> CGPoint {
        switch handle {
        case .topLeft: return CGPoint(x: rect.minX, y: rect.minY)
        case .topRight: return CGPoint(x: rect.maxX, y: rect.minY)
        case .bottomLeft: return CGPoint(x: rect.minX, y: rect.maxY)
        case .bottomRight: return CGPoint(x: rect.maxX, y: rect.maxY)
        }
    }

    private func resizeHandle(
        _ handle: AnnotationResizeHandle,
        in viewRect: CGRect,
        annotationID: Annotation.ID
    ) -> some View {
        ZStack {
            Circle()
                .fill(Color(nsColor: .windowBackgroundColor))
                .frame(width: 10, height: 10)
            Circle()
                .stroke(Color.accentColor, lineWidth: 2)
                .frame(width: 10, height: 10)
        }
        // 見た目より広い固定 pt のヒット領域を確保し、低ズームでも掴みやすくする。
        .frame(width: 24, height: 24)
        .contentShape(Rectangle())
        .position(handlePosition(handle, in: viewRect))
        .accessibilityElement(children: .ignore)
        .accessibilityIdentifier("annotation-resize-\(handle.accessibilityIdentifierSuffix)")
        .accessibilityLabel(handle.accessibilityLabel)
        .accessibilityHint("Drag to resize the selected annotation")
        .highPriorityGesture(
            DragGesture(minimumDistance: 0, coordinateSpace: .named(Self.coordinateSpaceName))
                .onChanged { value in
                    // 掴んだ時点の矩形を基準に固定する。ドラッグ中に基準を取り直すと、起点へ戻しても
                    // 元の矩形に戻らず、イベントが間引かれると角がポインタより先へ進む。
                    if activeHandle != handle {
                        activeHandle = handle
                        resizeStartRect = viewModel.selectedAnnotation.flatMap(selectedRect(for:))
                    }
                    guard let startRect = resizeStartRect, let imageBounds else { return }
                    // ヒット領域は角より広い。絶対位置ではなく掴んでからのドラッグ量で角を動かす。
                    viewModel.resizeAnnotation(
                        id: annotationID,
                        from: startRect,
                        handle: handle,
                        viewTranslation: value.translation,
                        mapper: mapper,
                        rectRole: rectRole,
                        imageBounds: imageBounds
                    )
                }
                .onEnded { _ in
                    activeHandle = nil
                    resizeStartRect = nil
                    viewModel.commitUndoCheckpoint()
                }
        )
    }

}

private extension AnnotationResizeHandle {
    var accessibilityIdentifierSuffix: String {
        switch self {
        case .topLeft: return "top-left"
        case .topRight: return "top-right"
        case .bottomLeft: return "bottom-left"
        case .bottomRight: return "bottom-right"
        }
    }
}
