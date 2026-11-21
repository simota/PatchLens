import Foundation
import os

/// 最近使ったプロジェクトの一覧を UserDefaults で保持する。
///
/// App Sandbox（user-selected read-write のみ）では、再起動後に素のパスを開く権限が無いため、
/// パス文字列ではなく **security-scoped bookmark** を保存する。resolve できなくなった
/// エントリ（ファイル削除・移動など）は開く時点で取り除く（stale 掃除）。
struct RecentProjectsStore {
    /// 1 エントリ。`name`/`path` はメニュー表示用、`bookmark` が開くための実体。
    struct Entry: Codable, Identifiable, Equatable {
        var name: String
        var path: String
        var bookmark: Data

        var id: String { path }
    }

    /// 一覧を保存する UserDefaults のキー。File メニューはこのキーを購読して作り直す。
    static let defaultsKey = "recentProjectBookmarks"
    private let key = Self.defaultsKey
    private let maxCount = 10
    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    func entries() -> [Entry] {
        guard let data = defaults.data(forKey: key) else { return [] }
        do {
            return try JSONDecoder().decode([Entry].self, from: data)
        } catch {
            // 読めない一覧は空として扱う（次の追加で置き換わる）。原因を追えるよう記録だけ残す。
            Logger(subsystem: "com.patchlens.PatchLens", category: "recent-projects")
                .error("Stored recent projects could not be read: \(error.localizedDescription)")
            return []
        }
    }

    /// 開く／保存に成功した URL を先頭へ記録する。呼び出し時点で URL への
    /// security-scoped アクセスを保持していること（bookmark 生成に必要）。
    func add(_ url: URL, replacing previousEntry: Entry? = nil) {
        let bookmark: Data
        do {
            bookmark = try url.bookmarkData(
                options: .withSecurityScope,
                includingResourceValuesForKeys: nil,
                relativeTo: nil
            )
        } catch {
            // 一覧に載らないだけで、開く／保存そのものは成功している。理由を追えるよう記録する。
            Logger(subsystem: "com.patchlens.PatchLens", category: "recent-projects")
                .error("Could not create a bookmark for a recent project: \(error.localizedDescription)")
            return
        }
        let entry = Entry(name: url.lastPathComponent, path: url.path, bookmark: bookmark)
        add(entry, replacing: previousEntry)
    }

    /// bookmark の生成成功後だけエントリを置換する。移動・改名で path が変わっても旧行を残さない。
    func add(_ entry: Entry, replacing previousEntry: Entry? = nil) {
        var list = entries().filter { $0.path != entry.path && $0.path != previousEntry?.path }
        list.insert(entry, at: 0)
        persist(Array(list.prefix(maxCount)))
    }

    /// エントリの bookmark を URL へ解決する。解決後の URL は
    /// `startAccessingSecurityScopedResource()` 可能（openProject の preflight がそのまま効く）。
    /// 解決できないエントリは nil（呼び出し側で `remove` して stale 掃除する）。
    func resolveURL(for entry: Entry) -> URL? {
        var isStale = false
        guard let url = try? URL(
            resolvingBookmarkData: entry.bookmark,
            options: .withSecurityScope,
            relativeTo: nil,
            bookmarkDataIsStale: &isStale
        ) else { return nil }
        // 移動などで bookmark が stale になっていたら、開けるうちに作り直して保存し直す。
        // add() は security-scoped アクセス保持中であることを要求する（bookmark 生成に必要）ため、
        // ここで一時的にアクセスを開始してから作り直す。
        if isStale {
            let didStart = url.startAccessingSecurityScopedResource()
            add(url, replacing: entry)
            if didStart { url.stopAccessingSecurityScopedResource() }
        }
        return url
    }

    func remove(_ entry: Entry) {
        persist(entries().filter { $0.path != entry.path })
    }

    func clear() {
        defaults.removeObject(forKey: key)
    }

    private func persist(_ list: [Entry]) {
        guard let data = try? JSONEncoder().encode(list) else { return }
        defaults.set(data, forKey: key)
    }
}
