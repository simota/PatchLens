import Foundation
import os

/// 直近に Export した出力先（利用者がパネルで選んだ親フォルダ）を UserDefaults に覚える（docs/spec/09 §出力先の記憶）。
///
/// 修正依頼は「直す → 書き出す → 渡す → 検収 → 次のラウンド」を繰り返すため、毎回同じ場所を選び直させない。
/// - パネルの初期位置にはパス文字列を使う（パネル自体が利用者の選択でアクセス権を与えるため bookmark は不要）。
/// - パネルを出さない Export Again には security-scoped bookmark を使う（App Sandbox では再起動後に
///   素のパスへ書けない。RecentProjectsStore と同じ方式）。bookmark を作れない・解決できない場合は
///   呼び出し側がパネルへ戻る。保存するのは場所だけで、書き出した内容やプロジェクトは記録しない。
struct ExportLocationStore {
    struct Location: Codable, Equatable {
        /// 表示・パネル初期位置用のパス。
        var path: String
        /// Export Again 用。作成できなかった場合は nil（パネルの初期位置だけに使う）。
        var bookmark: Data?

        /// メニューに出すフォルダ名。
        var displayName: String {
            let name = URL(fileURLWithPath: path, isDirectory: true).lastPathComponent
            return name.isEmpty ? path : name
        }
    }

    /// File メニューはこのキーを購読して Export Again の表示を作り直す。
    static let defaultsKey = "lastExportLocation"
    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    func location() -> Location? {
        Self.decode(defaults.data(forKey: Self.defaultsKey))
    }

    /// `@AppStorage` で受け取った生データからも同じ規則で読む（File メニュー用）。
    static func decode(_ data: Data?) -> Location? {
        guard let data, let location = try? JSONDecoder().decode(Location.self, from: data),
              !location.path.isEmpty else { return nil }
        return location
    }

    /// パネルの初期位置。記憶が無ければ nil（パネルの既定位置）。
    var lastDirectoryURL: URL? {
        location().map { URL(fileURLWithPath: $0.path, isDirectory: true) }
    }

    /// Export に成功した親フォルダを記録する。呼び出し時点でそのフォルダへの
    /// security-scoped アクセス（パネルの選択結果、または解決済み bookmark）を持っていること。
    func record(_ directory: URL) {
        let bookmark: Data?
        do {
            bookmark = try directory.bookmarkData(
                options: .withSecurityScope,
                includingResourceValuesForKeys: nil,
                relativeTo: nil
            )
        } catch {
            // パネルの初期位置としては使えるため、場所だけは記録する。
            Logger(subsystem: "com.patchlens.PatchLens", category: "export-location")
                .error("Could not create a bookmark for the export folder: \(error.localizedDescription)")
            bookmark = nil
        }
        persist(Location(path: directory.path, bookmark: bookmark))
    }

    /// Export Again の書き出し先を解決する。解決できた URL は `startAccessingSecurityScopedResource()`
    /// してから使う。bookmark が無い・解決できない（移動・削除・権限切れ）ときは nil（呼び出し側がパネルを出す）。
    func resolveBookmarkedDirectory() -> URL? {
        guard let location = location(), let bookmark = location.bookmark else { return nil }
        var isStale = false
        guard let url = try? URL(
            resolvingBookmarkData: bookmark,
            options: .withSecurityScope,
            relativeTo: nil,
            bookmarkDataIsStale: &isStale
        ) else { return nil }
        if isStale {
            // 移動・改名で古くなった bookmark は、アクセスできるうちに作り直す。
            let didStart = url.startAccessingSecurityScopedResource()
            record(url)
            if didStart { url.stopAccessingSecurityScopedResource() }
        }
        return url
    }

    func clear() {
        defaults.removeObject(forKey: Self.defaultsKey)
    }

    private func persist(_ location: Location) {
        guard let data = try? JSONEncoder().encode(location) else { return }
        defaults.set(data, forKey: Self.defaultsKey)
    }
}
