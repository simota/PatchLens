import SwiftUI
import UniformTypeIdentifiers

/// 画像・差分・注釈・選択を ZStack で重ねるキャンバス（docs/spec/10）。
struct CanvasEditorView: View {
    @EnvironmentObject private var viewModel: ProjectViewModel
    @State private var imageDropErrorMessage: String?

    var body: some View {
        AnnotatedCanvasView(viewModel: viewModel)
            // 著作中のリアルタイム Readability 診断 HUD（右上オーバーレイ）。ピル/パネル以外は透過する。
            .overlay(alignment: .topTrailing) {
                ReadabilityHUDView()
                    .environmentObject(viewModel)
            }
            .onDrop(of: [UTType.fileURL.identifier], isTargeted: nil) { providers in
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

                switch viewModel.project.mode {
                case .variants:
                    // variants モードではドロップ枚数によらず各画像を新しいパネルとして取り込む
                    // （docs/spec/16）。枚数で beforeAfter へ自動変換すると、Undo 不能なモード破壊になる。
                    for url in urls {
                        guard generation == viewModel.documentGeneration else { return }
                        try await viewModel.importImageAsNewVariant(at: url)
                    }
                case .single where urls.count == 1:
                    try await viewModel.importImages(at: urls, as: .source)
                case .single, .beforeAfter:
                    // single に 2 枚以上ドロップされたら before/after として取り込む
                    // （モードを自動的に beforeAfter へ）。
                    try await importBeforeAfterImages(urls)
                }
            } catch {
                guard generation == viewModel.documentGeneration else { return }
                imageDropErrorMessage = error.localizedDescription
            }
        }
    }

    private func importBeforeAfterImages(_ urls: [URL]) async throws {
        let generation = viewModel.documentGeneration
        if urls.count >= 2 {
            try await viewModel.importImages(at: [urls[0]], as: .before)
            guard generation == viewModel.documentGeneration else { return }
            try await viewModel.importImages(at: [urls[1]], as: .after)
        } else if let url = urls.first {
            // 1 枚のみ: 空いている before/after スロットへ割り当てる。
            try await viewModel.importImageIntoNextBeforeAfterSlot(at: url)
        }
    }
}
