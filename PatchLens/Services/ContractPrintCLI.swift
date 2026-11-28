import Foundation
import CoreGraphics

// `patchlens instructions --project <path.patchlens> [--format markdown|json|prompt]`（docs/spec/23）。
//
// `.patchlens` から、Export と同じ MarkdownRenderer / JSONRenderer で instructions.md / annotations.json の本文を
// 標準出力へ書く。画像の焼き込み（annotated.png）やマスクの適用は行わない。アプリを開かずに、
// リポジトリに置いたプロジェクトから契約を読む・CI で契約の差分を見るための読み取り専用コマンド。
// `--format prompt` は instructions.md を埋め込んだチャット用の依頼文（AgentChatPrompt、docs/spec/09）を出す。

struct ContractPrintOptions: Equatable {
    enum Format: String, Equatable {
        case markdown
        case json
        /// instructions.md を埋め込んだチャット用の依頼文（Export の手渡しシートの Copy Chat Prompt と同じ文）。
        case prompt
    }

    var projectPath: String
    var format: Format
}

enum ContractPrintCLI {
    static let usage = "Usage: patchlens instructions --project <path.patchlens> [--format markdown|json|prompt]"

    static func parseArguments(_ args: [String]) -> Result<ContractPrintOptions, AgentReportCLIError> {
        var project: String?
        var format: String?
        var index = 0
        while index < args.count {
            let flag = args[index]
            guard flag == "--project" || flag == "--format" else {
                return .failure(AgentReportCLIError("unrecognized argument: \(flag)"))
            }
            guard index + 1 < args.count, !args[index + 1].isEmpty, !args[index + 1].hasPrefix("-") else {
                return .failure(AgentReportCLIError("\(flag) requires a value"))
            }
            let value = args[index + 1]
            if flag == "--project" {
                guard project == nil else { return .failure(AgentReportCLIError("--project specified more than once")) }
                project = value
            } else {
                guard format == nil else { return .failure(AgentReportCLIError("--format specified more than once")) }
                format = value
            }
            index += 2
        }
        guard let project else { return .failure(AgentReportCLIError("missing required --project <path.patchlens>")) }
        guard let parsed = ContractPrintOptions.Format(rawValue: format ?? "markdown") else {
            return .failure(AgentReportCLIError("--format must be markdown, json or prompt"))
        }
        return .success(ContractPrintOptions(projectPath: project, format: parsed))
    }

    /// Export と同じ規則で寸法・倍率を決める: 主画像（role=source、無ければ先頭）の実寸が読めればそれ、
    /// 読めなければ asset の記録値、画像が無ければ 0×0（不明）。`readPixelSize` は実ファイルの寸法を返す
    /// （CLI では ImageIO のヘッダ読み取り、テストでは差し替え）。
    static func render(
        project: ProjectDocument,
        format: ContractPrintOptions.Format,
        readPixelSize: (String) -> CGSize? = { _ in nil }
    ) throws -> String {
        let primary = project.images.first(where: { $0.role == .source }) ?? project.images.first
        let imageSize: CGSize
        if let primary, let measured = readPixelSize(primary.path) {
            imageSize = measured
        } else if let first = project.images.first {
            imageSize = CGSize(width: max(1, first.width), height: max(1, first.height))
        } else {
            imageSize = .zero
        }
        let scale = project.images.first(where: { $0.role == .source })?.scale ?? project.images.first?.scale
        switch format {
        case .markdown:
            return try MarkdownRenderer().render(project: project, imageSize: imageSize, scale: scale)
        case .prompt:
            let markdown = try MarkdownRenderer().render(project: project, imageSize: imageSize, scale: scale)
            return AgentChatPrompt.render(instructionsMarkdown: markdown, mode: project.mode,
                                          protectedLabels: AgentChatPrompt.protectedLabels(in: project))
        case .json:
            return String(decoding: try JSONRenderer().render(project: project, imageSize: imageSize), as: UTF8.self)
        }
    }

    static func run(
        options: ContractPrintOptions,
        loadProject: (URL) throws -> ProjectDocument = { try ProjectStore().load(from: $0) },
        readPixelSize: (String) -> CGSize? = { _ in nil }
    ) throws -> String {
        let project: ProjectDocument
        do {
            project = try loadProject(URL(fileURLWithPath: options.projectPath))
        } catch {
            throw AgentReportCLIError("Failed to load project: \(options.projectPath): \(error)")
        }
        return try render(project: project, format: options.format, readPixelSize: readPixelSize)
    }
}
