import AppKit
import UniformTypeIdentifiers

/// クリップボードの内容から、取り込める画像を取り出す（docs/spec/22）。
///
/// - Finder でコピーした画像ファイルは、ファイル URL として扱う（ドロップと同じ）。
/// - スクリーンショット（⌃⇧⌘4 など）やブラウザ・デザインツールからコピーした画像は、画像データとして扱う。
/// - Finder で画像以外のファイルをコピーすると、クリップボードにはファイルのアイコン画像も載る。
///   そのアイコンを誤って取り込まないよう、ファイル URL があるときは画像データを見ない。
enum PasteboardImageReader {
    enum Content: Equatable {
        /// 画像ファイルの URL（クリップボード上の順序を維持）。
        case fileURLs([URL])
        /// 画像データ（PNG・TIFF・JPEG など、取り込み時に PNG へ統一する）。
        case imageData(Data)
        /// ファイルはあるが、どれも画像ではない。
        case nonImageFiles
    }

    /// 画像データとして読む型の優先順。macOS のスクリーンショットとほとんどのアプリは PNG か TIFF を載せる。
    static let preferredImageTypes: [NSPasteboard.PasteboardType] = [
        .png,
        .tiff,
        NSPasteboard.PasteboardType(UTType.jpeg.identifier),
        NSPasteboard.PasteboardType(UTType.heic.identifier),
    ]

    /// 取り込める内容が無ければ nil。
    static func content(of pasteboard: NSPasteboard) -> Content? {
        let fileURLs = (pasteboard.readObjects(
            forClasses: [NSURL.self],
            options: [.urlReadingFileURLsOnly: true]
        ) as? [URL]) ?? []
        if !fileURLs.isEmpty {
            let images = fileURLs.filter(ImageDropLoader.isImageFile)
            return images.isEmpty ? .nonImageFiles : .fileURLs(images)
        }
        for type in preferredImageTypes {
            if let data = pasteboard.data(forType: type), !data.isEmpty {
                return .imageData(data)
            }
        }
        // 上記以外の画像型（BMP・GIF・WebP など）。宣言順はコピー元アプリの優先順。
        for type in pasteboard.types ?? [] {
            guard let uti = UTType(type.rawValue), uti.conforms(to: .image),
                  let data = pasteboard.data(forType: type), !data.isEmpty else { continue }
            return .imageData(data)
        }
        return nil
    }
}
