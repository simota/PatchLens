import Foundation
import CoreGraphics
import ImageIO

/// `patchlens verify` の CLI 固有の接続部分（引数解釈・project/画像の解決）。
///
/// 採点コアそのもの（`AlignmentEstimator` / `ConformanceEngine`）は `ConformancePassRunner` を介して
/// GUI と共有する。ここにあるのは「CLI 入力（パス 2 つ）→ `ProjectDocument`/`CGImage` の解決」という
/// CLI 固有の薄いオーケストレーションのみで、`main.swift` はこれを呼ぶだけの薄いシェルにする
/// （docs/spec/15「ヘッドレス verify コントラクト」）。
enum HeadlessVerifyError: Error, Equatable {
    case invalidArguments(String)
    case projectLoadFailed(String)
    case imageLoadFailed(String)
    case unsupportedMode(String)

    var message: String {
        switch self {
        case .invalidArguments(let detail): return "Invalid arguments: \(detail)"
        case .projectLoadFailed(let detail): return "Failed to load project: \(detail)"
        case .imageLoadFailed(let detail): return "Failed to load image: \(detail)"
        case .unsupportedMode(let detail): return "Unsupported project mode: \(detail)"
        }
    }
}

struct HeadlessVerifyOptions: Equatable {
    var projectPath: String
    var screenshotPath: String
}

enum HeadlessVerifyCLI {

    // MARK: - Argument parsing (pure, testable without touching the filesystem)

    /// `verify` サブコマンド以降の引数（`--project` の値, `--screenshot` の値）を解釈する。
    /// 順不同・両方必須。未知フラグ・値欠落・多重指定は `.invalidArguments`。
    static func parseArguments(_ args: [String]) -> Result<HeadlessVerifyOptions, HeadlessVerifyError> {
        var projectPath: String?
        var screenshotPath: String?
        var index = 0
        while index < args.count {
            let arg = args[index]
            switch arg {
            case "--project":
                guard index + 1 < args.count,
                      !args[index + 1].isEmpty,
                      !args[index + 1].hasPrefix("--") else {
                    return .failure(.invalidArguments("--project requires a value"))
                }
                guard projectPath == nil else {
                    return .failure(.invalidArguments("--project specified more than once"))
                }
                projectPath = args[index + 1]
                index += 2
            case "--screenshot":
                guard index + 1 < args.count,
                      !args[index + 1].isEmpty,
                      !args[index + 1].hasPrefix("--") else {
                    return .failure(.invalidArguments("--screenshot requires a value"))
                }
                guard screenshotPath == nil else {
                    return .failure(.invalidArguments("--screenshot specified more than once"))
                }
                screenshotPath = args[index + 1]
                index += 2
            default:
                return .failure(.invalidArguments("unrecognized argument: \(arg)"))
            }
        }
        guard let projectPath else {
            return .failure(.invalidArguments("missing required --project <path.patchlens>"))
        }
        guard let screenshotPath else {
            return .failure(.invalidArguments("missing required --screenshot <after.png>"))
        }
        return .success(HeadlessVerifyOptions(projectPath: projectPath, screenshotPath: screenshotPath))
    }

    // MARK: - Image loading

    /// 明示パスから CGImage を読む。GUI の security-scoped bookmark は使わない
    /// （docs/spec/15「パスは明示的に渡す。GUI の security-scoped bookmark は使わない」）。
    static func loadCGImage(at path: String) throws -> CGImage {
        let url = URL(fileURLWithPath: path)
        guard FileManager.default.fileExists(atPath: url.path),
              let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else {
            throw HeadlessVerifyError.imageLoadFailed(path)
        }
        return image
    }

    /// baseline 画像（Conformance Pass の基準像）を `project.images` から解決する。
    /// `single`→source、`beforeAfter`→after。`variants` は Conformance Pass 未対応（docs/spec/16）。
    static func loadBaselineImage(project: ProjectDocument) throws -> CGImage {
        guard let role = ConformancePassRunner.baselineRole(for: project.mode) else {
            throw HeadlessVerifyError.unsupportedMode(
                "\(project.mode.rawValue) is not supported by Conformance Pass"
            )
        }
        guard let asset = project.images.first(where: { $0.role == role }) else {
            throw HeadlessVerifyError.imageLoadFailed("no \(role.rawValue) image in project")
        }
        return try loadCGImage(at: asset.path)
    }

    // MARK: - End-to-end run

    /// 引数解決済みオプションから最終ペイロードを組み立てる。project 読み込み・画像読み込みの
    /// 失敗はすべて `HeadlessVerifyError`（呼び出し側で exit 3 = invalid contract に写像する）。
    /// `featureFlag.conformancePass` の状態に関わらず、常に Conformance Pass を実行する
    /// （docs/spec/15「verify サブコマンドは常に Conformance Pass を実行する」）。
    static func run(options: HeadlessVerifyOptions) async throws -> VerifyContract.ResultPayload {
        let projectURL = URL(fileURLWithPath: options.projectPath)
        let project: ProjectDocument
        do {
            project = try ProjectStore().load(from: projectURL)
        } catch {
            throw HeadlessVerifyError.projectLoadFailed("\(options.projectPath): \(error)")
        }

        let baseline = try loadBaselineImage(project: project)
        let verify = try loadCGImage(at: options.screenshotPath)

        let (alignment, verdicts) = try await ConformancePassRunner.run(
            project: project, baseline: baseline, verify: verify
        )
        // stdout はエクスポート成果物と同じ表示ラベル（A1..An）で注釈を指す（docs/spec/07）。
        // 内部 ID を素通しすると、削除で繰り上がった後に instructions.md の A2 と verify の A3 が
        // 同じ注釈を指し、エージェントが別領域の結果として読む。採点対象は生存注釈だけなので必ず引ける。
        let labels = project.annotationDisplayLabels
        let labeled = verdicts.map { verdict -> ConformanceVerdict in
            var copy = verdict
            copy.annotationID = labels[verdict.annotationID] ?? verdict.annotationID
            return copy
        }
        return VerifyContract.buildResult(alignment: alignment, verdicts: labeled)
    }
}

extension ContractPrintCLI {
    /// 画像の実寸をヘッダから読む（全画素をデコードしない）。Export がデコードした画像の寸法と同じ値になる。
    /// 読めなければ nil（asset の記録値へ退避する）。
    static func pixelSize(atPath path: String) -> CGSize? {
        let url = URL(fileURLWithPath: path)
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? Int,
              let height = properties[kCGImagePropertyPixelHeight] as? Int,
              width > 0, height > 0 else { return nil }
        return CGSize(width: width, height: height)
    }
}
