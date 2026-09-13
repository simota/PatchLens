import SwiftUI
import AppKit
import UniformTypeIdentifiers

/// 左サイドバー。モードに応じた画像スロット（single=Source / beforeAfter=Before・After）を
/// サムネイル + 役割バッジ + 解像度付きで表示し、各スロットから直接割り当て・差し替えできる。
struct AssetSidebarView: View {
    @EnvironmentObject private var viewModel: ProjectViewModel
    /// ドロップ対象としてホバー中のスロット（ハイライト表示用）。
    @State private var targetedRole: ImageAsset.Role?
    @State private var dropErrorMessage: String?

    var body: some View {
        List {
            if viewModel.editorMode == .variants {
                // variants モード: variantAssets を panels として表示する。
                Section {
                    ForEach(viewModel.variantAssets) { asset in
                        variantPanelRow(asset)
                            .listRowInsets(EdgeInsets(top: 6, leading: 8, bottom: 6, trailing: 8))
                    }
                    // 新パネル追加ボタン（ファイル選択）。
                    Button {
                        addVariantPanel()
                    } label: {
                        Label("Add panel", systemImage: "plus.square.on.square")
                            .font(.system(size: 11))
                    }
                    .buttonStyle(.borderless)
                    .foregroundStyle(Color.accentColor)
                } header: {
                    Text("Variant Panels")
                }
            } else {
                Section("Images") {
                    ForEach(slots, id: \.self) { role in
                        slotRow(role)
                            .contentShape(Rectangle())
                            .onDrop(
                                of: [UTType.fileURL.identifier],
                                isTargeted: isTargetedBinding(role)
                            ) { providers in
                                handleDrop(providers, for: role)
                                return !providers.isEmpty
                            }
                            .overlay(
                                RoundedRectangle(cornerRadius: 6)
                                    .strokeBorder(Color.accentColor, lineWidth: 2)
                                    .opacity(targetedRole == role ? 1 : 0)
                            )
                            .listRowInsets(EdgeInsets(top: 6, leading: 8, bottom: 6, trailing: 8))
                    }
                }
            }
        }
        .frame(minWidth: 200)
        .alert(
            "Drop Image Failed",
            isPresented: Binding(
                get: { dropErrorMessage != nil },
                set: { if !$0 { dropErrorMessage = nil } }
            )
        ) {
            Button("OK", role: .cancel) { dropErrorMessage = nil }
        } message: {
            Text(dropErrorMessage ?? "")
        }
    }

    // MARK: - variants パネル行

    @ViewBuilder
    private func variantPanelRow(_ asset: ImageAsset) -> some View {
        let key = asset.variant?.key ?? asset.id
        let label = asset.variant?.label ?? key
        let isActive = viewModel.activeVariantKey == key
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Text(label.uppercased())
                    .font(.system(size: 11, weight: .bold, design: .rounded))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 2)
                    .background(
                        RoundedRectangle(cornerRadius: 4)
                            .fill(isActive ? Color.accentColor : Color(cgColor: BadgeStyle.color(0x64748B)))
                    )
                Spacer()
                if viewModel.image(forVariantKey: key) != nil {
                    Button {
                        replaceVariantPanel(key: key)
                    } label: {
                        Image(systemName: "arrow.triangle.2.circlepath")
                    }
                    .buttonStyle(.borderless)
                    .help("Replace \(label) image")
                    .accessibilityLabel("Replace \(label) image")
                }
                Button(role: .destructive) {
                    viewModel.deleteVariant(key: key)
                } label: {
                    Image(systemName: "trash")
                }
                .buttonStyle(.borderless)
                .help("Delete \(label) panel and its annotations")
                .accessibilityLabel("Delete \(label) panel and its annotations")
            }
            if let cgImage = viewModel.image(forVariantKey: key) {
                Image(decorative: cgImage, scale: 1, orientation: .up)
                    .resizable()
                    .interpolation(.medium)
                    .aspectRatio(contentMode: .fit)
                    .frame(maxWidth: .infinity)
                    .frame(maxHeight: 120)
                    .background(Color(nsColor: .controlBackgroundColor))
                    .clipShape(RoundedRectangle(cornerRadius: 6))
                    .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(.secondary.opacity(0.25)))
                Text("\(asset.width) × \(asset.height) px")
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(.secondary)
            } else {
                Button {
                    replaceVariantPanel(key: key)
                } label: {
                    RoundedRectangle(cornerRadius: 6)
                        .strokeBorder(style: StrokeStyle(lineWidth: 1.5, dash: [5, 4]))
                        .foregroundStyle(.secondary.opacity(0.5))
                        .frame(height: 60)
                        .overlay(
                            Label("Add image", systemImage: "plus.circle")
                                .font(.system(size: 11))
                                .foregroundStyle(.secondary)
                        )
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.vertical, 2)
        .contentShape(Rectangle())
        .onTapGesture { viewModel.activeVariantKey = key }
        .contextMenu {
            Button(role: .destructive) {
                viewModel.deleteVariant(key: key)
            } label: {
                Label("Delete \(label) Panel", systemImage: "trash")
            }
        }
    }

    private func addVariantPanel() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.canCreateDirectories = false
        panel.allowsMultipleSelection = false
        panel.allowedContentTypes = [.image]
        panel.prompt = "Add Panel"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        let generation = viewModel.documentGeneration
        Task {
            guard generation == viewModel.documentGeneration else { return }
            do {
                try await viewModel.importImageAsNewVariant(at: url)
            } catch {
                guard generation == viewModel.documentGeneration else { return }
                dropErrorMessage = error.localizedDescription
            }
        }
    }

    private func replaceVariantPanel(key: String) {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.canCreateDirectories = false
        panel.allowsMultipleSelection = false
        panel.allowedContentTypes = [.image]
        panel.prompt = "Replace"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        let generation = viewModel.documentGeneration
        Task {
            guard generation == viewModel.documentGeneration else { return }
            do {
                // 既存パネルを差し替える: 同じ key/label を維持して画像だけ入れ替える
                // （importImageAsNewVariant は新パネル追加用なのでここでは使わない）。
                try await viewModel.replaceVariantImage(key: key, url: url)
            } catch {
                guard generation == viewModel.documentGeneration else { return }
                dropErrorMessage = error.localizedDescription
            }
        }
    }

    private func isTargetedBinding(_ role: ImageAsset.Role) -> Binding<Bool> {
        Binding(
            get: { targetedRole == role },
            set: { targetedRole = $0 ? role : nil }
        )
    }

    /// スロットに落とされた画像をそのスロットの役割で取り込む（役割が明示されるため確実）。
    /// 複数枚ドロップされても先頭 1 枚のみをそのスロットへ割り当てる。
    private func handleDrop(_ providers: [NSItemProvider], for role: ImageAsset.Role) {
        let generation = viewModel.documentGeneration
        Task {
            do {
                let urls = try await ImageDropLoader.imageURLs(from: providers)
                guard generation == viewModel.documentGeneration else { return }
                guard let url = urls.first else {
                    // 画像以外のファイルが落とされたときは沈黙させず明示する。
                    dropErrorMessage = "The dropped file is not an image."
                    return
                }
                try await viewModel.loadImage(at: url, as: role)
            } catch {
                guard generation == viewModel.documentGeneration else { return }
                dropErrorMessage = error.localizedDescription
            }
        }
    }

    /// モードに応じた表示スロット。single=source、beforeAfter=before/after（docs/spec/06）。
    /// variants モードは variants セクションで別表示するためここは空を返す。
    private var slots: [ImageAsset.Role] {
        switch viewModel.editorMode {
        case .beforeAfter: return [.before, .after]
        case .variants:    return []
        case .single:      return [.source]
        }
    }

    @ViewBuilder
    private func slotRow(_ role: ImageAsset.Role) -> some View {
        let asset = viewModel.project.images.first { $0.role == role }
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Text(label(for: role))
                    .font(.system(size: 11, weight: .bold, design: .rounded))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 2)
                    .background(RoundedRectangle(cornerRadius: 4).fill(Color(cgColor: color(for: role))))
                Spacer()
                if asset != nil {
                    Button {
                        openImage(for: role)
                    } label: {
                        Image(systemName: "arrow.triangle.2.circlepath")
                    }
                    .buttonStyle(.borderless)
                    .help("Replace \(label(for: role).lowercased()) image")
                    .accessibilityLabel("Replace \(label(for: role).lowercased()) image")
                }
            }

            if let asset, let image = viewModel.image(for: role) {
                Image(decorative: image, scale: 1, orientation: .up)
                    .resizable()
                    .interpolation(.medium)
                    .aspectRatio(contentMode: .fit)
                    .frame(maxWidth: .infinity)
                    .frame(maxHeight: 120)
                    .background(Color(nsColor: .controlBackgroundColor))
                    .clipShape(RoundedRectangle(cornerRadius: 6))
                    .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(.secondary.opacity(0.25)))

                Text("\(asset.width) × \(asset.height) px")
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(.secondary)
            } else {
                Button {
                    openImage(for: role)
                } label: {
                    RoundedRectangle(cornerRadius: 6)
                        .strokeBorder(style: StrokeStyle(lineWidth: 1.5, dash: [5, 4]))
                        .foregroundStyle(.secondary.opacity(0.5))
                        .frame(height: 84)
                        .overlay(
                            VStack(spacing: 4) {
                                Image(systemName: "plus.circle")
                                Text("Add \(label(for: role).capitalized) image")
                                    .font(.system(size: 11))
                            }
                            .foregroundStyle(.secondary)
                        )
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.vertical, 2)
    }

    private func label(for role: ImageAsset.Role) -> String {
        switch role {
        case .source: return "SOURCE"
        case .before: return "BEFORE"
        case .after: return "AFTER"
        }
    }

    /// 役割の意味色（BEFORE=青 / AFTER=緑、キャンバス・書き出し側と共有。SOURCE=スレート）。
    private func color(for role: ImageAsset.Role) -> CGColor {
        switch role {
        case .source: return BadgeStyle.color(0x64748B)
        case .before: return BadgeStyle.color(0x2563EB)
        case .after: return BadgeStyle.color(0x22C55E)
        }
    }

    /// 指定スロット専用の画像選択。役割を固定して読み込むため before/after を確実に振り分けられる。
    private func openImage(for role: ImageAsset.Role) {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.canCreateDirectories = false
        panel.allowsMultipleSelection = false
        panel.allowedContentTypes = [.image]
        panel.prompt = "Choose"

        guard panel.runModal() == .OK, let url = panel.url else { return }
        let generation = viewModel.documentGeneration
        Task {
            guard generation == viewModel.documentGeneration else { return }
            do {
                try await viewModel.loadImage(at: url, as: role)
            } catch {
                guard generation == viewModel.documentGeneration else { return }
                dropErrorMessage = error.localizedDescription
            }
        }
    }
}
