import Foundation

// `patchlens verify --project <path.patchlens> --screenshot <after.png>` (docs/spec/15).
//
// This file is a thin argument-parsing / stdout-stderr-exitcode shell only. All grading logic
// lives in shared sources under PatchLens/Services (ConformancePassRunner, VerifyContract,
// HeadlessVerifyRunner), compiled into both this tool target and the app target so
// PatchLensTests can exercise them directly with @testable import PatchLens.

private func writeStderr(_ message: String) {
    FileHandle.standardError.write(Data((message + "\n").utf8))
}

private let usage = "Usage: patchlens verify --project <path.patchlens> --screenshot <after.png>"

let arguments = Array(CommandLine.arguments.dropFirst())

guard let subcommand = arguments.first else {
    writeStderr(usage)
    exit(VerifyContract.ExitCode.invalidContract.rawValue)
}

guard subcommand == "verify" else {
    writeStderr("Unknown subcommand: \(subcommand)")
    writeStderr(usage)
    exit(VerifyContract.ExitCode.invalidContract.rawValue)
}

switch HeadlessVerifyCLI.parseArguments(Array(arguments.dropFirst())) {
case .failure(let error):
    writeStderr(error.message)
    writeStderr(usage)
    exit(VerifyContract.ExitCode.invalidContract.rawValue)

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
        exit(VerifyContract.ExitCode.invalidContract.rawValue)
    } catch {
        writeStderr("\(error)")
        exit(VerifyContract.ExitCode.invalidContract.rawValue)
    }
}
