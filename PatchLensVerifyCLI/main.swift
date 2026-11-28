import Foundation

// `patchlens verify --project <path.patchlens> --screenshot <after.png>` (docs/spec/15).
// `patchlens report --project <path.patchlens> --report <reply.md|-> [--format text|json]` (docs/spec/23).
// `patchlens instructions --project <path.patchlens> [--format markdown|json|prompt]` (docs/spec/23, 09).
//
// This file is a thin argument-parsing / stdout-stderr-exitcode shell only. All logic lives in shared
// sources under PatchLens/Services (ConformancePassRunner, VerifyContract, HeadlessVerifyRunner,
// AgentReportCheck, AgentReportCLI, ContractPrintCLI, AgentChatPrompt), compiled into both this tool target and the app
// target so PatchLensTests can exercise them directly with @testable import PatchLens.

private func writeStderr(_ message: String) {
    FileHandle.standardError.write(Data((message + "\n").utf8))
}

private func writeStdout(_ text: String) {
    FileHandle.standardOutput.write(Data(text.utf8))
    if !text.hasSuffix("\n") { FileHandle.standardOutput.write(Data([0x0A])) }
}

private let verifyUsage = "Usage: patchlens verify --project <path.patchlens> --screenshot <after.png>"
// 既存の verify の stderr を変えないため、サブコマンド不明時の 1 行目は従来どおり verify の書式を出し、
// 他のサブコマンドを続けて示す。
private let usage = [verifyUsage, AgentReportCLI.usage, ContractPrintCLI.usage].joined(separator: "\n")
private let invalid = VerifyContract.ExitCode.invalidContract.rawValue

let arguments = Array(CommandLine.arguments.dropFirst())

guard let subcommand = arguments.first else {
    writeStderr(usage)
    exit(invalid)
}

switch subcommand {
case "verify":
    switch HeadlessVerifyCLI.parseArguments(Array(arguments.dropFirst())) {
    case .failure(let error):
        writeStderr(error.message)
        writeStderr(verifyUsage)
        exit(invalid)

    case .success(let options):
        do {
            let result = try await HeadlessVerifyCLI.run(options: options)
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.sortedKeys]
            let data = try encoder.encode(result)
            FileHandle.standardOutput.write(data)
            FileHandle.standardOutput.write(Data([0x0A]))
            exit(VerifyContract.exitCode(for: result.verdicts).rawValue)
        } catch let error as HeadlessVerifyError {
            writeStderr(error.message)
            exit(invalid)
        } catch {
            writeStderr("\(error)")
            exit(invalid)
        }
    }

case "report":
    switch AgentReportCLI.parseArguments(Array(arguments.dropFirst())) {
    case .failure(let error):
        writeStderr(error.message)
        writeStderr(AgentReportCLI.usage)
        exit(AgentReportContract.ExitCode.invalidInput.rawValue)

    case .success(let options):
        do {
            let result = try AgentReportCLI.run(options: options)
            writeStdout(result.output)
            exit(result.exitCode.rawValue)
        } catch let error as AgentReportCLIError {
            writeStderr(error.message)
            exit(AgentReportContract.ExitCode.invalidInput.rawValue)
        } catch {
            writeStderr("\(error)")
            exit(AgentReportContract.ExitCode.invalidInput.rawValue)
        }
    }

case "instructions":
    switch ContractPrintCLI.parseArguments(Array(arguments.dropFirst())) {
    case .failure(let error):
        writeStderr(error.message)
        writeStderr(ContractPrintCLI.usage)
        exit(invalid)

    case .success(let options):
        do {
            writeStdout(try ContractPrintCLI.run(options: options, readPixelSize: ContractPrintCLI.pixelSize(atPath:)))
            exit(0)
        } catch let error as AgentReportCLIError {
            writeStderr(error.message)
            exit(invalid)
        } catch {
            writeStderr("\(error)")
            exit(invalid)
        }
    }

default:
    writeStderr("Unknown subcommand: \(subcommand)")
    writeStderr(usage)
    exit(invalid)
}
