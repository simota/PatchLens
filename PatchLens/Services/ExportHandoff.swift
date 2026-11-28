import Foundation

/// Export 直後に見せる「契約の手渡し」。書き出した時点の注釈から、契約の一文と
/// エージェント非依存の依頼文を作る。送信はせず、依頼文はユーザーがコピーして貼る。
struct ExportHandoff: Identifiable, Equatable {
    let folderURL: URL
    let readmePath: URL
    /// 注釈を焼き込んだ `annotated.png`。チャット欄などへ画像として貼れるよう、シートからコピーできる。
    let annotatedImagePath: URL
    /// 書き出した `instructions.md`。チャット用の依頼文（`chatPrompt`）はこのファイルの本文を埋め込む。
    let markdownPath: URL
    /// 書き出し直後に読んだ instructions.md の本文。Export Again の書き出し先はアクセス権（security scope）を
    /// Export の完了で手放すため、シートを開いた後では読めないことがある。読めなければ nil で、コピー時に読み直す。
    let exportedMarkdown: String?
    /// 画像の読み方（single / before・after / variants）をチャット用の依頼文で説明するために持つ。
    let mode: ProjectMode
    let changeCount: Int
    /// 確定済み Do Not Change 注釈の表示ラベル（instructions.md の `## Do not change` と同じ順）。
    let protectedLabels: [String]

    var id: URL { folderURL }

    /// 件数の数え方は instructions.md の Summary と同じ（confirmed のうち doNotChange か否か）。
    init(project: ProjectDocument, result: ExportResult,
         readText: (URL) -> String? = { try? String(contentsOf: $0, encoding: .utf8) }) {
        let confirmed = project.annotations.filter { $0.status == .confirmed }
        folderURL = result.folderURL
        readmePath = result.readmePath
        annotatedImagePath = result.annotatedImagePath
        markdownPath = result.markdownPath
        exportedMarkdown = readText(result.markdownPath)
        mode = project.mode
        changeCount = confirmed.filter { !$0.doNotChange }.count
        protectedLabels = AgentChatPrompt.protectedLabels(in: project)
    }

    /// ファイルを読めないチャット欄へ貼る依頼文。書き出した instructions.md の本文をそのまま埋め込む
    /// （書き出し後にプロジェクトを編集しても、渡した契約と食い違わない）。画像は別にコピーして添付する。
    func chatPrompt(readText: (URL) throws -> String = { try String(contentsOf: $0, encoding: .utf8) }) throws -> String {
        AgentChatPrompt.render(instructionsMarkdown: try exportedMarkdown ?? readText(markdownPath), mode: mode,
                               protectedLabels: protectedLabels)
    }

    /// 例: "2 changes requested · 1 protected area must not change (A3)"
    var summary: String {
        var text = "\(changeCount) change\(changeCount == 1 ? "" : "s") requested"
        if !protectedLabels.isEmpty {
            let count = protectedLabels.count
            text += " · \(count) protected area\(count == 1 ? "" : "s") must not change (\(protectedLabels.joined(separator: ", ")))"
        }
        return text
    }

    /// エージェントへ貼る依頼文。保護 ID を名指しし、ID ごとの報告を求める（instructions.md の結びと同じ形）。
    /// 結果は約束しない。
    var request: String {
        var sentences = ["Apply the UI change contract in \(Self.codeSpan(readmePath.path))."]
        if !protectedLabels.isEmpty {
            sentences.append("Keep \(AgentChatPrompt.list(protectedLabels)) unchanged.")
        }
        sentences.append("Report what you changed by ID.")
        return sentences.joined(separator: " ")
    }

    /// パスをコードスパンで囲む。タイトルや親フォルダ名のバッククォートは Export フォルダ名の
    /// 正規化で消えないため、1 個の区切りで囲むとパスの途中でスパンが閉じ、エージェントが
    /// 切れたパスを読む。CommonMark に従い、パス中の最長の連続より 1 つ長い区切りを使う。
    static func codeSpan(_ text: String) -> String {
        var longestRun = 0
        var run = 0
        for character in text {
            run = character == "`" ? run + 1 : 0
            longestRun = max(longestRun, run)
        }
        let fence = String(repeating: "`", count: longestRun + 1)
        // 端のバッククォートは区切りと連結するため空白で離す（両端の空白 1 つは表示時に除かれる）。
        let padded = text.hasPrefix("`") || text.hasSuffix("`") ? " \(text) " : text
        return fence + padded + fence
    }
}
