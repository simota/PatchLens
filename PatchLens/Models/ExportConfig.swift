import Foundation

struct ExportConfig: Equatable {
    enum Template: String, Codable {
        case codingAgentPatch
        case pixelDiff
    }

    enum OutputQuality: String, Codable, CaseIterable {
        case standard
        case high
        case ultra

        /// (outputWidth, outputScale) のプリセット。論理幅を広げ、指示エリアを読みやすくする。
        /// standard ≈ 2000px / high ≈ 5200px / ultra ≈ 9600px（device pixel）
        static func preset(for quality: OutputQuality) -> (outputWidth: Int, outputScale: Double) {
            switch quality {
            case .standard: return (2000, 1.0)
            case .high:     return (2600, 2.0)
            case .ultra:    return (3200, 3.0)
            }
        }
    }

    var template: Template
    var quality: OutputQuality
    var outputWidth: Int
    var outputScale: Double
    var includeSourceImages: Bool
    var includeZoomedDetails: Bool
    var showLegend: Bool
    /// 人間向けレビュー用ファイル（human_summary.md / human_annotated.png）を並出力するかどうか
    /// （docs/spec/18）。既定 `true` — 指定なしで人間向け出力も含める。OFF にすると既存 LLM 向け
    /// 出力のみを byte-identical に生成する。
    var includeHumanReadable: Bool

    /// quality を適用し、対応する outputWidth / outputScale をセットする。
    mutating func applyQuality(_ q: OutputQuality) {
        quality = q
        let preset = OutputQuality.preset(for: q)
        outputWidth = preset.outputWidth
        outputScale = preset.outputScale
    }

    static let `default` = ExportConfig(
        template: .codingAgentPatch,
        quality: .high,
        outputWidth: 2600,
        outputScale: 2.0,
        includeSourceImages: true,
        includeZoomedDetails: true,
        showLegend: true,
        includeHumanReadable: true
    )
}

// MARK: - Codable (manual to support backward-compatible `quality` default)

extension ExportConfig: Codable {
    enum CodingKeys: String, CodingKey {
        case template, quality, outputWidth, outputScale
        case includeSourceImages, includeZoomedDetails
        case showLegend
        case includeHumanReadable
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        template                = try c.decode(Template.self, forKey: .template)
        quality                 = try c.decodeIfPresent(OutputQuality.self, forKey: .quality) ?? .high
        outputWidth             = try c.decode(Int.self, forKey: .outputWidth)
        outputScale             = try c.decode(Double.self, forKey: .outputScale)
        includeSourceImages     = try c.decode(Bool.self, forKey: .includeSourceImages)
        includeZoomedDetails    = try c.decode(Bool.self, forKey: .includeZoomedDetails)
        showLegend              = try c.decode(Bool.self, forKey: .showLegend)
        // 旧プロジェクトファイル（このキーを持たない）にも新既定の true を充てる。
        // 既存プロジェクトを開いたときも指定なしで人間向け出力が含まれる（docs/spec/18）。
        includeHumanReadable    = try c.decodeIfPresent(Bool.self, forKey: .includeHumanReadable) ?? true
        // 旧プロジェクトファイルは includeMarkdown / includeJSON / includeCoordinatesFooter / showGrid /
        // numberingStyle を含むことがあるが、これらは何も消費しない dead flag だったため削除済み（YAGNI）。
        // JSONDecoder は未知キーを無視するのでデコードは失敗しない。
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(template,                forKey: .template)
        try c.encode(quality,                 forKey: .quality)
        try c.encode(outputWidth,             forKey: .outputWidth)
        try c.encode(outputScale,             forKey: .outputScale)
        try c.encode(includeSourceImages,     forKey: .includeSourceImages)
        try c.encode(includeZoomedDetails,    forKey: .includeZoomedDetails)
        try c.encode(showLegend,              forKey: .showLegend)
        try c.encode(includeHumanReadable,    forKey: .includeHumanReadable)
    }
}
