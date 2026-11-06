import Foundation
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers
import os

/// クリップボードから貼り付けた画像データを、取り込み元のファイルとして書き出す領域（docs/spec/22）。
///
/// PatchLens の画像取り込みはファイル（`ImageAsset.path`）を起点にしている。貼り付けた画像には
/// 元ファイルが無いため、アプリ自身のコンテナ（App Sandbox 下の Application Support）へ PNG として
/// 書き出し、ドロップや Open Image と同じ取り込み経路へ渡す。ユーザーのファイルには書き込まない。
///
/// - 保存時は `ProjectStore` がパッケージの `images/` へ、未保存のまま異常終了した場合は
///   `RecoveryStore` が退避領域へ、それぞれコピーする。この領域のファイルは取り込み元の一時的な実体。
/// - 起動時に、前回までのセッションが残した古いファイルを `prune` で削除する。
struct PastedImageStore: Sendable {
    private static let logger = Logger(subsystem: "com.patchlens.PatchLens", category: "paste")

    let directoryURL: URL

    init(directoryURL: URL) {
        self.directoryURL = directoryURL
    }

    /// アプリ本体の既定領域。テスト・UI テスト実行中は実ユーザーの領域に触れないよう一時フォルダを使う。
    static func applicationDefault() -> PastedImageStore {
        let environment = ProcessInfo.processInfo.environment
        let isTesting = UITestSupport.isEnabled || environment["XCTestConfigurationFilePath"] != nil
        if !isTesting,
           let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first {
            return PastedImageStore(directoryURL: support
                .appendingPathComponent("PatchLens", isDirectory: true)
                .appendingPathComponent("Pasted Images", isDirectory: true))
        }
        return PastedImageStore(directoryURL: FileManager.default.temporaryDirectory
            .appendingPathComponent("patchlens-pasted-\(UUID().uuidString)", isDirectory: true))
    }

    /// 画像データを PNG ファイルとして書き出し、その URL を返す。
    ///
    /// PNG はバイト列をそのまま保存する。TIFF・JPEG・HEIC などは ImageIO で PNG へ変換し、
    /// DPI などのメタデータを引き継ぐ（`ImageImportService` が DPI から Retina 倍率を判別するため）。
    /// 画像として読めないデータは書き出さずに throw する。
    func write(_ data: Data, now: Date = Date()) throws -> URL {
        guard !data.isEmpty,
              let source = CGImageSourceCreateWithData(data as CFData, nil),
              CGImageSourceGetCount(source) > 0 else {
            throw PatchLensError.unsupportedImageType
        }
        // 先頭フレームを実際に decode できることを確かめる（ヘッダだけ正しい壊れたデータを弾く）。
        guard let image = CGImageSourceCreateImageAtIndex(source, 0, nil),
              image.width > 0, image.height > 0 else {
            throw PatchLensError.imageLoadFailed
        }

        let fileManager = FileManager.default
        do {
            try fileManager.createDirectory(at: directoryURL, withIntermediateDirectories: true)
        } catch {
            throw PatchLensError.fileWriteFailed(directoryURL)
        }
        let url = uniqueFileURL(for: now)
        let sourceType = CGImageSourceGetType(source).map { $0 as String }
        if sourceType == UTType.png.identifier {
            do {
                try data.write(to: url, options: .atomic)
            } catch {
                throw PatchLensError.fileWriteFailed(url)
            }
            return url
        }
        guard let destination = CGImageDestinationCreateWithURL(
            url as CFURL, UTType.png.identifier as CFString, 1, nil
        ) else {
            throw PatchLensError.fileWriteFailed(url)
        }
        CGImageDestinationAddImageFromSource(destination, source, 0, nil)
        guard CGImageDestinationFinalize(destination) else {
            try? fileManager.removeItem(at: url)
            throw PatchLensError.fileWriteFailed(url)
        }
        return url
    }

    /// `interval` より前に更新されたファイルを削除する。起動直後に呼ぶ。
    ///
    /// 前回までのセッションで貼り付けた画像は、保存済みならパッケージに、未保存なら自動退避領域に
    /// コピーが残っているため、ここにある実体は不要になっている。起動直後の現セッションの貼り付けを
    /// 消さないよう、更新から `interval` 経ったものだけを対象にする。
    @discardableResult
    func prune(olderThan interval: TimeInterval = 24 * 60 * 60, now: Date = Date()) -> Int {
        let fileManager = FileManager.default
        guard let entries = try? fileManager.contentsOfDirectory(
            at: directoryURL,
            includingPropertiesForKeys: [.contentModificationDateKey, .isRegularFileKey],
            options: [.skipsHiddenFiles]
        ) else { return 0 }
        let cutoff = now.addingTimeInterval(-interval)
        var removed = 0
        for entry in entries {
            guard let values = try? entry.resourceValues(forKeys: [.contentModificationDateKey, .isRegularFileKey]),
                  values.isRegularFile == true,
                  let modified = values.contentModificationDate, modified < cutoff else { continue }
            do {
                try fileManager.removeItem(at: entry)
                removed += 1
            } catch {
                Self.logger.error("Could not prune pasted image \(entry.lastPathComponent): \(error.localizedDescription)")
            }
        }
        return removed
    }

    /// "Pasted Image 2026-11-06 at 10.12.30.png"。同じ秒に複数回貼り付けたら " 2"、" 3" … を付ける。
    /// ファイル名（拡張子を除く）は画像 ID になり、annotations.json などに現れる。
    private func uniqueFileURL(for date: Date) -> URL {
        let base = "Pasted Image \(Self.timestampFormatter.string(from: date))"
        var candidate = directoryURL.appendingPathComponent("\(base).png")
        var suffix = 2
        while FileManager.default.fileExists(atPath: candidate.path) {
            candidate = directoryURL.appendingPathComponent("\(base) \(suffix).png")
            suffix += 1
        }
        return candidate
    }

    private static var timestampFormatter: DateFormatter {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd 'at' HH.mm.ss"
        return formatter
    }
}
