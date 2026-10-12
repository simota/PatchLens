import Foundation

// MARK: - Text-layout diagnostics（docs/spec/09 §LLM Readability Diagnostics: Small Text / Overlapping Callouts）
//
// どちらも config（outputWidth/outputScale）に依存するため 1-arg `run(on:)` には置けない。
// Human Readable 診断（includeHumanReadable ゲート）とは独立の軸なので、フラグの値に関わらず
// 常に評価する（`run(on:config:)` から無条件で呼ばれる）。
extension ReadabilityDiagnostics {
    private static let smallTextThresholdPx: CGFloat = 14

    func runTextLayoutDiagnostics(on project: ProjectDocument, config: ExportConfig) -> [Diagnostic] {
        let confirmedAnnotations = project.annotations.filter { $0.status == .confirmed }
        guard !confirmedAnnotations.isEmpty else { return [] }

        var diagnostics: [Diagnostic] = []

        // Small Text: 出力サイズが小さいと ID バッジ / instruction 本文が判読できなくなる。
        let minPx = SheetRenderer.smallestRenderedTextPx(project: project, config: config)
        if minPx < Self.smallTextThresholdPx {
            diagnostics.append(Diagnostic(
                severity: .warning,
                code: "small-text",
                message: "Rendered badge/instruction text is ~\(Int(minPx.rounded()))px tall at outputWidth=\(config.outputWidth) "
                    + "(minimum \(Int(Self.smallTextThresholdPx))px recommended) — raise outputWidth/outputScale, "
                    + "or split the export when its longest edge reaches the pixel limit.",
                annotationID: nil
            ))
        }

        // Overlapping Callouts: バッジが重なって自動配置により避退させられている。
        let collisionCount = SheetRenderer.badgeCollisionCount(project: project, config: config)
        if collisionCount > 0 {
            diagnostics.append(Diagnostic(
                severity: .warning,
                code: "overlapping-callouts",
                message: "\(collisionCount) ID badge(s) had to be displaced to avoid overlapping another badge — "
                    + "consider spacing out target regions or splitting the export.",
                annotationID: nil
            ))
        }

        return diagnostics
    }
}
