import SwiftUI

// MARK: - Zoom Insets
extension InspectorView {
    @ViewBuilder
    func zoomInsetRows(for inset: ZoomInset) -> some View {
        HStack {
            Text(inset.id)
                .font(.system(.subheadline, design: .monospaced))
                .foregroundStyle(Color(cgColor: BadgeStyle.color(0x22C55E)))
            Spacer()
            Button(role: .destructive) {
                viewModel.deleteZoomInset(id: inset.id)
            } label: {
                Image(systemName: "trash")
            }
            .buttonStyle(.borderless)
            .help("Delete \(inset.id)")
            .accessibilityLabel("Delete \(inset.id)")
        }
        IMEStableTextField("Caption", text: zoomCaptionBinding(for: inset))
        let mag = zoomMagnificationBinding(for: inset)
        Stepper(
            "Magnification: \(String(format: "%.1f", mag.wrappedValue))×",
            value: mag,
            in: 2.0...6.0,
            step: 0.5
        )
    }

    private func zoomCaptionBinding(for inset: ZoomInset) -> Binding<String> {
        Binding {
            currentZoomInset(for: inset.id)?.caption ?? ""
        } set: { caption in
            viewModel.updateZoomInsetCaption(caption, for: inset.id)
        }
    }

    private func zoomMagnificationBinding(for inset: ZoomInset) -> Binding<Double> {
        Binding {
            currentZoomInset(for: inset.id)?.magnification ?? inset.magnification
        } set: { magnification in
            viewModel.updateZoomInsetMagnification(magnification, for: inset.id)
        }
    }

    private func currentZoomInset(for id: ZoomInset.ID) -> ZoomInset? {
        viewModel.project.zoomInsets.first { $0.id == id }
    }
}
