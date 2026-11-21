import Foundation
import os

/// 未保存の作業を、クラッシュ・強制終了・電源断から守る自動退避領域（docs/spec/21_crash_recovery.md）。
///
/// ユーザーのファイル（開いている `.patchlens` や取り込み元画像）には一切書き込まない。
/// アプリ自身のコンテナ（App Sandbox 下の Application Support）に、`.patchlens` と同じ構造の
/// `Recovered.patchlens`（project.json + images/）と、起動時の確認に使う `recovery-info.json` を置く。
///
/// - 取り込み元画像は、サンドボックスでは再起動後に読めなくなるため退避領域へコピーする。
///   同じ取り込み元（パス・サイズ・更新日時が同じ）は一度だけコピーし、以後の自動退避では再利用する。
/// - 書き込み・削除は直列キューで実行し、編集中のメインスレッドを止めない。順序は呼び出し順に保たれる。
/// - 退避データは保存成功・明示的な破棄・未保存変更のない状態への遷移で削除する。
final class RecoveryStore: @unchecked Sendable {
    /// 起動時の確認に表示する退避データの概要。
    struct Info: Codable, Equatable {
        var savedAt: Date
        var title: String
        var mode: ProjectMode
        var annotationCount: Int
        var imageCount: Int
        /// 退避時に開いていた `.patchlens` のパス（未保存の新規なら nil）。表示と Save As の初期値のみに使う。
        var originalPath: String?
    }

    private struct CopiedImage {
        var name: String
        var size: Int?
        var modified: Date?
    }

    private static let logger = Logger(subsystem: "com.patchlens.PatchLens", category: "recovery")

    let rootURL: URL
    var packageURL: URL { rootURL.appendingPathComponent("Recovered.patchlens", isDirectory: true) }
    var infoURL: URL { rootURL.appendingPathComponent("recovery-info.json") }
    private var imagesURL: URL { packageURL.appendingPathComponent("images", isDirectory: true) }

    private let queue = DispatchQueue(label: "com.patchlens.PatchLens.recovery", qos: .utility)
    /// 取り込み元パス → 退避領域内のコピー。`queue` 上でのみ読み書きする。
    private var copiedImages: [String: CopiedImage] = [:]

    init(rootURL: URL) {
        self.rootURL = rootURL
    }

    /// アプリ本体で使う既定の退避領域。テスト・UI テスト実行中は実ユーザーの退避データに触れないよう nil。
    static func applicationDefault() -> RecoveryStore? {
        let environment = ProcessInfo.processInfo.environment
        if UITestSupport.isEnabled || environment["XCTestConfigurationFilePath"] != nil {
            return nil
        }
        guard let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first else {
            return nil
        }
        return RecoveryStore(rootURL: support
            .appendingPathComponent("PatchLens", isDirectory: true)
            .appendingPathComponent("Recovery", isDirectory: true))
    }

    // MARK: - Query

    /// 前回のセッションが残した退避データ。`project.json` が無ければ退避なしとみなす。
    /// 概要ファイルだけが壊れている場合も、作業内容を失わないよう最小限の概要で復元を提案する。
    func pendingInfo() -> Info? {
        let fileManager = FileManager.default
        let jsonURL = packageURL.appendingPathComponent("project.json")
        guard fileManager.fileExists(atPath: jsonURL.path) else { return nil }
        if let data = fileManager.contents(atPath: infoURL.path),
           let info = try? Self.decoder.decode(Info.self, from: data) {
            return info
        }
        let modified = (try? fileManager.attributesOfItem(atPath: jsonURL.path)[.modificationDate]) as? Date
        return Info(savedAt: modified ?? Date(), title: "", mode: .single,
                    annotationCount: 0, imageCount: 0, originalPath: nil)
    }

    /// 退避したプロジェクトを読み込む。画像パスは退避領域内の絶対パスへ解決される。
    func loadProject() throws -> ProjectDocument {
        try ProjectStore().load(from: packageURL)
    }

    // MARK: - Write / Clear

    /// 現在のドキュメントを非同期に退避する。`historyImages` は Undo/Redo だけが参照する画像で、
    /// 既に退避領域にあるものを削除しないために使う（新たにコピーはしない）。
    func write(_ project: ProjectDocument, preserving historyImages: [ImageAsset] = [], originalPath: String?) {
        queue.async { [self] in
            do {
                try writeNow(project, preserving: historyImages, originalPath: originalPath)
            } catch {
                Self.logger.error("Could not write recovery snapshot: \(error.localizedDescription)")
            }
        }
    }

    /// 退避データを非同期に削除する。先に積まれた書き込みの後に実行される。
    func clear() {
        queue.async { [self] in clearNow() }
    }

    /// 終了直前など、戻る前に削除を完了させたい場合に使う。
    func clearAndWait() {
        queue.sync { clearNow() }
    }

    /// 積まれた書き込み・削除の完了を待つ（終了処理・テスト用）。
    func waitUntilIdle() {
        queue.sync {}
    }

    /// 読み込めない退避データを、削除せずに別名へ退ける。自動退避が上書きしないようにするため。
    /// 退けた先の URL を返す（移動できなければ nil）。
    @discardableResult
    func quarantine() -> URL? {
        queue.sync { () -> URL? in
            let fileManager = FileManager.default
            guard fileManager.fileExists(atPath: packageURL.path) else { return nil }
            let stamp = Self.quarantineFormatter.string(from: Date())
            var destination = rootURL.appendingPathComponent("Unrecoverable-\(stamp).patchlens", isDirectory: true)
            var suffix = 2
            while fileManager.fileExists(atPath: destination.path) {
                destination = rootURL.appendingPathComponent("Unrecoverable-\(stamp)-\(suffix).patchlens", isDirectory: true)
                suffix += 1
            }
            do {
                try fileManager.moveItem(at: packageURL, to: destination)
                try? fileManager.removeItem(at: infoURL)
                copiedImages.removeAll()
                return destination
            } catch {
                Self.logger.error("Could not set aside unreadable recovery data: \(error.localizedDescription)")
                return nil
            }
        }
    }

    // MARK: - Implementation (queue only)

    private func clearNow() {
        let fileManager = FileManager.default
        // 概要を先に消す。途中で失敗しても「概要だけ残り中身がない」状態にはならない。
        try? fileManager.removeItem(at: infoURL)
        if fileManager.fileExists(atPath: packageURL.path) {
            do {
                try fileManager.removeItem(at: packageURL)
            } catch {
                Self.logger.error("Could not remove recovery snapshot: \(error.localizedDescription)")
            }
        }
        copiedImages.removeAll()
    }

    private func writeNow(_ project: ProjectDocument, preserving historyImages: [ImageAsset], originalPath: String?) throws {
        let fileManager = FileManager.default
        try fileManager.createDirectory(at: imagesURL, withIntermediateDirectories: true)
        let resolvedImagesDir = imagesURL.resolvingSymlinksInPath().standardizedFileURL

        var retained = Set<String>()
        func isInsideRecovery(_ url: URL) -> Bool {
            url.resolvingSymlinksInPath().standardizedFileURL.deletingLastPathComponent() == resolvedImagesDir
        }

        // 復元後のセッションでは画像が退避領域内を指す。その場合は再コピーせず名前だけ保持する。
        for asset in historyImages where asset.path.hasPrefix("/") {
            let url = URL(fileURLWithPath: asset.path)
            if isInsideRecovery(url) { retained.insert(url.lastPathComponent) }
        }

        func pack(_ asset: ImageAsset) throws -> ImageAsset {
            // 相対パスはメモリ上には現れない想定。解決基準が異なるため、そのまま残さず欠落扱いで保持する。
            guard asset.path.hasPrefix("/") else { return asset }
            let sourceURL = URL(fileURLWithPath: asset.path)
            var copy = asset
            if isInsideRecovery(sourceURL) {
                let name = sourceURL.resolvingSymlinksInPath().lastPathComponent
                retained.insert(name)
                copy.path = "images/\(name)"
                return copy
            }
            let resolvedSource = sourceURL.resolvingSymlinksInPath()
            guard let attributes = try? fileManager.attributesOfItem(atPath: resolvedSource.path),
                  attributes[.type] as? FileAttributeType == .typeRegular else {
                // 取り込み元が読めない: 退避は続け、パスはそのまま（復元時は画像欠落として表示される）。
                return asset
            }
            let size = (attributes[.size] as? NSNumber)?.intValue
            let modified = attributes[.modificationDate] as? Date
            if let cached = copiedImages[asset.path], cached.size == size, cached.modified == modified,
               fileManager.fileExists(atPath: imagesURL.appendingPathComponent(cached.name).path) {
                retained.insert(cached.name)
                copy.path = "images/\(cached.name)"
                return copy
            }
            let name = Self.recoveryFileName(for: asset, sourceURL: resolvedSource)
            try fileManager.copyItem(at: resolvedSource, to: imagesURL.appendingPathComponent(name))
            copiedImages[asset.path] = CopiedImage(name: name, size: size, modified: modified)
            retained.insert(name)
            copy.path = "images/\(name)"
            return copy
        }

        var packaged = project
        packaged.schemaVersion = ProjectDocument.currentSchemaVersion
        packaged.images = try project.images.map { try pack($0) }
        if let verify = project.verifyImageRef {
            packaged.verifyImageRef = try pack(verify)
        }

        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(packaged)
        // 次回起動時に開けない JSON で、前回の正しい退避を置き換えない。
        _ = try JSONDecoder().decode(ProjectDocument.self, from: data)
        try data.write(to: packageURL.appendingPathComponent("project.json"), options: .atomic)

        // project.json の書き込み後に、参照されなくなった退避画像を整理する。
        // 整理に失敗しても退避そのものは成立しているので続行する（次回の退避で再試行される）。
        if let entries = try? fileManager.contentsOfDirectory(at: imagesURL, includingPropertiesForKeys: nil) {
            for entry in entries where !retained.contains(entry.lastPathComponent) {
                do {
                    try fileManager.removeItem(at: entry)
                } catch {
                    Self.logger.error("Could not prune recovery image \(entry.lastPathComponent): \(error.localizedDescription)")
                }
            }
        }
        copiedImages = copiedImages.filter { retained.contains($0.value.name) }

        let info = Info(savedAt: Date(), title: project.title, mode: project.mode,
                        annotationCount: project.annotations.count, imageCount: project.images.count,
                        originalPath: originalPath)
        try Self.encoder.encode(info).write(to: infoURL, options: .atomic)
    }

    /// 退避領域内で衝突しない名前。取り込み元の名前は使わない（同名の別画像を区別するため）。
    private static func recoveryFileName(for asset: ImageAsset, sourceURL: URL) -> String {
        let allowed = Set("abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-_")
        let stem = String(asset.id.filter { allowed.contains($0) }.prefix(40))
        let ext = sourceURL.pathExtension.filter { allowed.contains($0) }
        let unique = UUID().uuidString.prefix(8).lowercased()
        let base = stem.isEmpty ? "image-\(unique)" : "\(stem)-\(unique)"
        return ext.isEmpty ? "\(base).png" : "\(base).\(ext)"
    }

    // 共有の可変オブジェクトをキュー外と共有しないよう、使うたびに作る（呼び出し頻度は低い）。
    private static var encoder: JSONEncoder {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        return encoder
    }

    private static var decoder: JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }

    private static var quarantineFormatter: DateFormatter {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        return formatter
    }
}
