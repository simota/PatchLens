import SwiftUI
import UniformTypeIdentifiers

/// 画像・差分・注釈・選択を ZStack で重ねるキャンバス。
struct CanvasEditorView: View {
    @EnvironmentObject private var viewModel: ProjectViewModel
    @State private var imageDropErrorMessage: String?
    @State private var isDropTargeted = false

    var body: some View {
        VStack(spacing: 0) {
            AnnotatedCanvasView(viewModel: viewModel)
                .accessibilityElement(children: .contain)
                .accessibilityIdentifier("annotation-canvas")
                .overlay {
                    if isDropTargeted {
                        RoundedRectangle(cornerRadius: 8)
                            .strokeBorder(Color.accentColor, style: StrokeStyle(lineWidth: 3, dash: [8, 4]))
                            .padding(6)
                            .allowsHitTesting(false)
                    }
                }
            Divider()
            HStack(spacing: 12) {
                Text("Tool · \(viewModel.canvasState.tool.displayName)")
                    .font(.caption.weight(.medium))
                    .lineLimit(1)
                Text(isDropTargeted ? "Drop to import images" : "Drag images onto the canvas, or paste with ⇧⌘V")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .layoutPriority(-1)
                Spacer(minLength: 0)
                ReadabilityHUDView()
                    .environmentObject(viewModel)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .background(Color(nsColor: .windowBackgroundColor))
        }
        .onDrop(of: [UTType.fileURL.identifier], isTargeted: $isDropTargeted) { providers in
            importDroppedImageFiles(from: providers)
            return !providers.isEmpty
        }
        .alert(
            "Drop Image Failed",
            isPresented: Binding(
                get: { imageDropErrorMessage != nil },
                set: { if !$0 { imageDropErrorMessage = nil } }
            )
        ) {
            Button("OK", role: .cancel) { imageDropErrorMessage = nil }
        } message: {
            Text(imageDropErrorMessage ?? "")
        }
    }

    private func importDroppedImageFiles(from providers: [NSItemProvider]) {
        let generation = viewModel.documentGeneration
        Task {
            do {
                let urls = try await ImageDropLoader.imageURLs(from: providers)
                guard generation == viewModel.documentGeneration else { return }
                guard !urls.isEmpty else {
                    // 画像以外のファイルが落とされたときは沈黙させず明示する。
                    imageDropErrorMessage = "The dropped file is not an image."
                    return
                }

                // ドロップ・Open Image・貼り付けで同じ規則を使う（ProjectViewModel+Paste.swift）。
                try await viewModel.importImagesFollowingModeRules(urls)
            } catch {
                guard generation == viewModel.documentGeneration else { return }
                imageDropErrorMessage = error.localizedDescription
            }
        }
    }
}
