import CoreGraphics
import Foundation

// MARK: - Export Preview markdown cache（demand R-3）
extension ProjectViewModel {
    /// Export Preview（`ExportPreviewView`）が表示する instructions.md（+ human_summary.md）テキスト。
    /// SwiftUI の body は選択変更などでも再評価されるが、`ExportRenderer.renderMarkdown` は内部で
    /// ソース画像を毎回 CGImageSource からデコードするため、素の computed property のままだと
    /// 無関係な再評価のたびにディスク I/O が走ってしまう。`project`（Equatable）が前回と同一なら
    /// キャッシュを再利用し、注釈編集などで実際に内容が変わったときだけ再レンダリングする。
    var exportPreviewMarkdown: String {
        if let cache = exportPreviewMarkdownCache, cache.project == project {
            return cache.text
        }
        let text = Self.renderExportPreviewMarkdown(project: project)
        exportPreviewMarkdownCache = (project: project, text: text)
        return text
    }

    /// Visual Preflight（`ExportPreviewView`）が表示する最終 PNG。export と同じ `ExportRenderer.renderImage`
    /// を、UI スレッドを塞がないよう detached タスクで描画する。古い要求の破棄は呼び出し側が行う。
    static func renderExportPreviewImage(project: ProjectDocument) async throws -> CGImage {
        let config = project.exportConfig
        return try await Task.detached(priority: .userInitiated) {
            try await ExportRenderer().renderImage(project: project, config: config)
        }.value
    }

    /// renderMarkdown は throws なので失敗時はメッセージ文字列を返す（ExportPreviewView の既存挙動）。
    /// includeHumanReadable=true のときは末尾に human_summary.md のプレビューを連結する（docs/spec/18）。
    private static func renderExportPreviewMarkdown(project: ProjectDocument) -> String {
        var combined: String
        do {
            combined = try ExportRenderer().renderMarkdown(project: project)
        } catch {
            return "Failed to render instructions.md:\n\(error.localizedDescription)"
        }
        if project.exportConfig.includeHumanReadable {
            do {
                let humanSummary = try HumanSummaryRenderer().render(project: project)
                combined += "\n\n---\n\n"
                combined += "<!-- human_summary.md preview (docs/spec/18) -->\n\n"
                combined += humanSummary
            } catch {
                combined += "\n\nFailed to render human_summary.md:\n\(error.localizedDescription)"
            }
        }
        return combined
    }
}
