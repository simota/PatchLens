import Foundation

// `patchlens report --project <path.patchlens> --report <reply.md|->  [--format text|json]`（docs/spec/23）。
//
// 引数解析・JSON 契約・テキスト出力・終了コードを持つ。照合そのものは AgentReportCheck（アプリと共有）。
// CLI の main.swift は入出力だけを扱い、この型を呼ぶ。

/// `patchlens report` の JSON 契約（docs/schemas/agent_report_check.schema.json）。
enum AgentReportContract {
    static let contractVersion = "1.0"
    static let kind = "patchlens-agent-report-check"

    /// 0 = 注意点なし、1 = 注意が必要な項目または契約外の参照がある、3 = 引数・入力の誤り
    /// （`patchlens verify` の invalid contract と同じ値）。
    enum ExitCode: Int32 {
        case clean = 0
        case needsAttention = 1
        case invalidInput = 3
    }

    struct Payload: Encodable, Equatable {
        struct Summary: Encodable, Equatable {
            var items: Int
            var reported: Int
            var needsAttention: Int
            var strayReferences: Int
        }

        struct EvidencePayload: Encodable, Equatable {
            var line: Int
            var text: String
        }

        struct ItemPayload: Encodable, Equatable {
            var id: String
            var role: String
            var claim: String
            var verdict: String?
            var issues: [String]
            var evidence: [EvidencePayload]
        }

        struct StrayPayload: Encodable, Equatable {
            var id: String
            var kind: String
            var evidence: [EvidencePayload]
        }

        var contractVersion: String
        var kind: String
        var summary: Summary
        var items: [ItemPayload]
        var strayReferences: [StrayPayload]
        /// エージェントへ返す確認文。注意点がなければ null。
        var followUp: String?

        enum CodingKeys: String, CodingKey {
            case contractVersion, kind, summary, items, strayReferences, followUp
        }

        func encode(to encoder: Encoder) throws {
            var container = encoder.container(keyedBy: CodingKeys.self)
            try container.encode(contractVersion, forKey: .contractVersion)
            try container.encode(kind, forKey: .kind)
            try container.encode(summary, forKey: .summary)
            try container.encode(items, forKey: .items)
            try container.encode(strayReferences, forKey: .strayReferences)
            // null を明示する（キーの有無で分岐させない）。
            if let followUp { try container.encode(followUp, forKey: .followUp) } else { try container.encodeNil(forKey: .followUp) }
        }
    }

    static func payload(for check: AgentReportCheck) -> Payload {
        func evidence(_ list: [AgentReportCheck.Evidence]) -> [Payload.EvidencePayload] {
            list.map { Payload.EvidencePayload(line: $0.line, text: $0.text) }
        }
        return Payload(
            contractVersion: contractVersion,
            kind: kind,
            summary: .init(
                items: check.items.count,
                reported: check.reportedCount,
                needsAttention: check.attentionItems.count,
                strayReferences: check.strayReferences.count
            ),
            items: check.items.map {
                Payload.ItemPayload(
                    id: $0.label, role: $0.role.rawValue, claim: $0.claim.rawValue,
                    verdict: $0.verdict?.rawValue, issues: $0.issues.map(\.rawValue), evidence: evidence($0.evidence)
                )
            },
            strayReferences: check.strayReferences.map {
                Payload.StrayPayload(id: $0.label, kind: $0.kind.rawValue, evidence: evidence($0.evidence))
            },
            followUp: check.followUpMessage()
        )
    }

    static func exitCode(for check: AgentReportCheck) -> ExitCode {
        check.needsAttention ? .needsAttention : .clean
    }

    /// 人が端末で読むテキスト出力。項目ごとに 1 行、根拠の行番号を添える。
    static func text(for check: AgentReportCheck) -> String {
        var lines = [check.summary, ""]
        for item in check.items {
            var line = "\(item.needsAttention ? "!" : " ") \(item.label) [\(item.role.displayName)] \(item.claim.displayName)"
            if let verdict = item.verdict { line += " · verify: \(verdict.rawValue)" }
            // claim と同じ文言の issue（Not reported など）は繰り返さない。
            let issueNames = item.issues.map(\.displayName).filter { $0 != item.claim.displayName }
            if !issueNames.isEmpty { line += " — " + issueNames.joined(separator: "; ") }
            if !item.evidence.isEmpty { line += " (line \(item.evidence.map { String($0.line) }.joined(separator: ", ")))" }
            lines.append(line)
        }
        if !check.strayReferences.isEmpty {
            lines.append("")
            lines.append("Outside the contract:")
            for stray in check.strayReferences {
                let reason = stray.kind == .unknown ? "no such ID in the project" : "not part of the exported contract"
                let where_ = stray.evidence.map { String($0.line) }.joined(separator: ", ")
                lines.append("! \(stray.label) — \(reason) (line \(where_))")
            }
        }
        if let followUp = check.followUpMessage() {
            lines.append("")
            lines.append("Follow-up message:")
            lines.append(followUp)
        }
        return lines.joined(separator: "\n")
    }
}

struct AgentReportCLIOptions: Equatable {
    enum Format: String, Equatable {
        case text
        case json
    }

    var projectPath: String
    /// `-` は標準入力。
    var reportPath: String
    var format: Format
}

enum AgentReportCLI {
    static let usage = "Usage: patchlens report --project <path.patchlens> --report <reply.md|-> [--format text|json]"

    /// `report` サブコマンド以降の引数を解釈する。順不同。`--project` と `--report` は必須。
    /// 未知フラグ・値欠落・多重指定・未知の形式はエラー。`--report -` は標準入力を読む。
    static func parseArguments(_ args: [String]) -> Result<AgentReportCLIOptions, AgentReportCLIError> {
        var values: [String: String] = [:]
        var index = 0
        while index < args.count {
            let flag = args[index]
            guard ["--project", "--report", "--format"].contains(flag) else {
                return .failure(AgentReportCLIError("unrecognized argument: \(flag)"))
            }
            guard index + 1 < args.count else { return .failure(AgentReportCLIError("\(flag) requires a value")) }
            let value = args[index + 1]
            // `-`（標準入力）だけは `--report` の値として許す。それ以外の `--` 始まりは値の書き忘れとみなす。
            guard !value.isEmpty, !value.hasPrefix("--") else { return .failure(AgentReportCLIError("\(flag) requires a value")) }
            guard values[flag] == nil else { return .failure(AgentReportCLIError("\(flag) specified more than once")) }
            if value == "-", flag != "--report" { return .failure(AgentReportCLIError("\(flag) requires a value")) }
            values[flag] = value
            index += 2
        }
        guard let project = values["--project"] else { return .failure(AgentReportCLIError("missing required --project <path.patchlens>")) }
        guard let report = values["--report"] else { return .failure(AgentReportCLIError("missing required --report <reply.md|->")) }
        let formatValue = values["--format"] ?? "text"
        guard let format = AgentReportCLIOptions.Format(rawValue: formatValue) else {
            return .failure(AgentReportCLIError("--format must be text or json"))
        }
        return .success(AgentReportCLIOptions(projectPath: project, reportPath: report, format: format))
    }

    /// 報告文を UTF-8 として読む。上限を超える入力は読み切る前に拒否する。
    static func readReport(path: String, standardInput: () -> Data = { FileHandle.standardInput.readDataToEndOfFile() }) throws -> String {
        let limit = AgentReportCheck.maximumReportBytes
        let data: Data
        if path == "-" {
            data = standardInput()
        } else {
            let url = URL(fileURLWithPath: path)
            let handle: FileHandle
            do { handle = try FileHandle(forReadingFrom: url) } catch {
                throw AgentReportCLIError("cannot read report: \(path)")
            }
            defer { try? handle.close() }
            // 読み取りの失敗を空の報告として扱わない（「返答を貼ってください」という誤った案内になる）。
            // nil は EOF（空のファイル）で、照合が空の報告として拒否する。
            do { data = try handle.read(upToCount: limit + 1) ?? Data() } catch {
                throw AgentReportCLIError("cannot read report: \(path)")
            }
        }
        guard data.count <= limit else {
            throw AgentReportCLIError(AgentReportCheck.CheckError.reportTooLarge(bytes: data.count).message)
        }
        guard let text = String(data: data, encoding: .utf8) else {
            throw AgentReportCLIError("the report is not valid UTF-8: \(path)")
        }
        return text
    }

    /// 引数解決済みの実行。stdout に出す文字列と終了コードを返す（入出力は呼び出し側）。
    static func run(
        options: AgentReportCLIOptions,
        loadProject: (URL) throws -> ProjectDocument = { try ProjectStore().load(from: $0) },
        standardInput: () -> Data = { FileHandle.standardInput.readDataToEndOfFile() }
    ) throws -> (output: String, exitCode: AgentReportContract.ExitCode) {
        let project: ProjectDocument
        do {
            project = try loadProject(URL(fileURLWithPath: options.projectPath))
        } catch {
            throw AgentReportCLIError("Failed to load project: \(options.projectPath): \(error)")
        }
        let report = try readReport(path: options.reportPath, standardInput: standardInput)
        let check: AgentReportCheck
        do {
            check = try AgentReportCheck.check(report: report, project: project)
        } catch let error as AgentReportCheck.CheckError {
            throw AgentReportCLIError(error.message)
        }
        let output: String
        switch options.format {
        case .text:
            output = AgentReportContract.text(for: check)
        case .json:
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.sortedKeys]
            let data = try encoder.encode(AgentReportContract.payload(for: check))
            output = String(decoding: data, as: UTF8.self)
        }
        return (output, AgentReportContract.exitCode(for: check))
    }
}

struct AgentReportCLIError: Error, Equatable {
    var message: String
    init(_ message: String) { self.message = message }
}
