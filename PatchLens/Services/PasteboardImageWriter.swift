import AppKit

/// 書き出した PNG をクリップボードへ置く（docs/spec/22）。
///
/// 1 つの項目に PNG データとファイル URL の両方を載せる。チャット欄・画像を受け付けるターミナルの
/// エージェント・画像エディタは PNG データを、Finder やファイル添付を受け付けるアプリはファイルを貼り付ける。
/// 送信はしない。どこへ貼るかは利用者が決める。
enum PasteboardImageWriter {
    private static let pngSignature: [UInt8] = [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]

    static func writePNG(at url: URL, to pasteboard: NSPasteboard) throws {
        let data: Data
        do {
            data = try Data(contentsOf: url, options: .mappedIfSafe)
        } catch {
            throw PatchLensError.imageLoadFailed
        }
        // 書き出し後に別の内容へ置き換わったファイルを、PNG として貼らせない。
        guard data.count > pngSignature.count, Array(data.prefix(pngSignature.count)) == pngSignature else {
            throw PatchLensError.unsupportedImageType
        }
        let item = NSPasteboardItem()
        item.setData(data, forType: .png)
        item.setString(url.absoluteString, forType: .fileURL)
        pasteboard.clearContents()
        guard pasteboard.writeObjects([item]) else {
            throw PatchLensError.exportFailed
        }
    }
}
