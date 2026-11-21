import Foundation

// MARK: - Text-layout diagnostics（docs/spec/09 §LLM Readability Diagnostics: Small Text / Overlapping Callouts）
//
// どちらも config（outputWidth/outputScale）に依存するため 1-arg `run(on:)` には置けない。
// Human Readable 診断（includeHumanReadable ゲート）とは独立の軸なので、フラグの値に関わらず
// 常に評価する（`run(on:config:)` から無条件で呼ばれる）。
extension ReadabilityDiagnostics {
    // `run(on:config:)` は SheetRenderer（AppKit / CoreText）の計測を呼ぶため、Foundation だけの
    // ReadabilityDiagnostics.swift には置かない（基本診断 `run(on:)` を scripts/portable-swift-test.sh で
    // 実行できるようにする）。

    /// 既存 9 章診断 + config 依存のテキストレイアウト診断（Small Text / Overlapping Callouts, docs/spec/09）
    /// + 人間向け 6 診断（docs/spec/18 §LLM Readability Diagnostics）を合成する公開オーバーロード。
    /// テキストレイアウト診断は human-readable 専用機能ではないため `includeHumanReadable` の値に
    /// 関わらず常に評価する。`config.includeHumanReadable=false` のときは人間向け 6 診断だけが
    /// 追加されない（= 1-arg `run(on:)` と完全同一ではなくなり得る。テキストレイアウト診断がどちらも
    /// 発火しない config では従来どおり 1-arg と同一集合になる）。
    func run(on project: ProjectDocument, config: ExportConfig) -> [Diagnostic] {
        let base = run(on: project) + runTextLayoutDiagnostics(on: project, config: config)
        guard config.includeHumanReadable else { return sortDiagnostics(base) }
        let humanReadable = runHumanReadable(on: project, config: config)
        // 並び順は run(on:) と同じ規約に合わせて再ソートする（warning → info、ID 昇順）。
        return sortDiagnostics(base + humanReadable)
    }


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
