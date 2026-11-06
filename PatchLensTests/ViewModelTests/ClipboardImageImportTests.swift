import XCTest
import AppKit
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers
@testable import PatchLens

/// クリップボードからの画像取り込み（docs/spec/22）。
/// 書き出し領域・クリップボードの読み取り・モード別の取り込み規則・差し替え確認の判定・Export 画像のコピー。
@MainActor
final class ClipboardImageImportTests: XCTestCase {

    // MARK: - Fixtures

    private func makeDirectory(_ label: String) throws -> URL {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("\(label)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: directory) }
        return directory
    }

    private func makeImage(width: Int = 40, height: Int = 30, gray: CGFloat = 0.5) -> CGImage {
        let colorSpace = CGColorSpace(name: CGColorSpace.sRGB)!
        let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                space: colorSpace, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        context.setFillColor(CGColor(red: gray, green: gray, blue: gray, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        return context.makeImage()!
    }

    /// 指定形式の画像データ。`dpi` を与えると Retina 判定に使われる DPI メタデータを付ける。
    private func makeImageData(type: UTType, width: Int = 40, height: Int = 30, dpi: Double? = nil) throws -> Data {
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data as CFMutableData, type.identifier as CFString, 1, nil) else {
            throw NSError(domain: "fixture", code: 1)
        }
        var properties: [CFString: Any] = [:]
        if let dpi {
            properties[kCGImagePropertyDPIWidth] = dpi
            properties[kCGImagePropertyDPIHeight] = dpi
        }
        CGImageDestinationAddImage(destination, makeImage(width: width, height: height), properties as CFDictionary)
        guard CGImageDestinationFinalize(destination) else { throw NSError(domain: "fixture", code: 2) }
        return data as Data
    }

    private func makePNGFile(named name: String, in directory: URL, gray: CGFloat = 0.5) throws -> URL {
        let url = directory.appendingPathComponent(name)
        let destination = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil)!
        CGImageDestinationAddImage(destination, makeImage(gray: gray), nil)
        guard CGImageDestinationFinalize(destination) else { throw NSError(domain: "fixture", code: 3) }
        return url
    }

    private func makePasteboard() -> NSPasteboard {
        let pasteboard = NSPasteboard(name: NSPasteboard.Name("PatchLensTests-\(UUID().uuidString)"))
        pasteboard.clearContents()
        addTeardownBlock { pasteboard.releaseGlobally() }
        return pasteboard
    }

    private func makeViewModel(mode: ProjectMode) throws -> (ProjectViewModel, PastedImageStore) {
        let store = PastedImageStore(directoryURL: try makeDirectory("pasted"))
        return (ProjectViewModel(project: .empty(mode: mode), pastedImageStore: store), store)
    }

    private func annotation(_ id: String) -> Annotation {
        Annotation(
            id: id, type: .spacing, mode: .single,
            targetRect: RectValue(x: 0, y: 0, width: 10, height: 10),
            beforeRect: nil, afterRect: nil, callout: nil,
            instruction: "Instruction for \(id).",
            before: nil, after: nil, priority: .medium,
            classification: nil, doNotChange: false, tags: [], status: .confirmed
        )
    }

    /// `.fileURLs` のファイル名。一時フォルダの /private 前置などパス表記の差を比較に持ち込まない。
    private func fileNames(_ content: PasteboardImageReader.Content?) -> [String]? {
        guard case .fileURLs(let urls) = content else { return nil }
        return urls.map(\.lastPathComponent)
    }

    // MARK: - PastedImageStore

    func testWritePNGKeepsBytesAndUsesTimestampedName() throws {
        let store = PastedImageStore(directoryURL: try makeDirectory("pasted"))
        let png = try makeImageData(type: .png)
        var components = DateComponents()
        components.calendar = Calendar(identifier: .gregorian)
        components.timeZone = TimeZone.current
        components.year = 2026; components.month = 11; components.day = 6
        components.hour = 10; components.minute = 12; components.second = 30
        let date = try XCTUnwrap(components.date)

        let first = try store.write(png, now: date)
        let second = try store.write(png, now: date)

        XCTAssertEqual(first.lastPathComponent, "Pasted Image 2026-11-06 at 10.12.30.png")
        XCTAssertEqual(second.lastPathComponent, "Pasted Image 2026-11-06 at 10.12.30 2.png",
                       "同じ秒の貼り付けで前の画像を上書きしない")
        XCTAssertEqual(try Data(contentsOf: first), png, "PNG は再エンコードせずそのまま保存する")
    }

    func testWriteTIFFConvertsToPNGAndKeepsRetinaScale() async throws {
        let store = PastedImageStore(directoryURL: try makeDirectory("pasted"))
        let tiff = try makeImageData(type: .tiff, width: 80, height: 60, dpi: 144)

        let url = try store.write(tiff)

        let source = try XCTUnwrap(CGImageSourceCreateWithURL(url as CFURL, nil))
        XCTAssertEqual(CGImageSourceGetType(source) as String?, UTType.png.identifier)
        let loaded = try await ImageImportService().loadImage(at: url)
        XCTAssertEqual(loaded.asset.width, 80)
        XCTAssertEqual(loaded.asset.height, 60)
        XCTAssertEqual(loaded.asset.scale, 2.0, "スクリーンショットの DPI（144）から @2x を判別できること")
    }

    func testWriteRejectsNonImageDataWithoutCreatingFiles() throws {
        let directory = try makeDirectory("pasted")
        let store = PastedImageStore(directoryURL: directory)

        XCTAssertThrowsError(try store.write(Data("not an image".utf8)))
        XCTAssertThrowsError(try store.write(Data()))

        let entries = (try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []
        XCTAssertTrue(entries.isEmpty, "読めないデータでファイルを残さない")
    }

    func testPruneRemovesOnlyOldFiles() throws {
        let store = PastedImageStore(directoryURL: try makeDirectory("pasted"))
        let png = try makeImageData(type: .png)
        let old = try store.write(png, now: Date(timeIntervalSince1970: 1_000))
        try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(-3 * 24 * 60 * 60)],
                                              ofItemAtPath: old.path)
        let recent = try store.write(png, now: Date(timeIntervalSince1970: 2_000))

        let removed = store.prune()

        XCTAssertEqual(removed, 1)
        XCTAssertFalse(FileManager.default.fileExists(atPath: old.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: recent.path), "起動直後の現セッションの貼り付けは消さない")
    }

    func testPruneOnMissingDirectoryIsNoOp() {
        let store = PastedImageStore(directoryURL: FileManager.default.temporaryDirectory
            .appendingPathComponent("missing-\(UUID().uuidString)", isDirectory: true))
        XCTAssertEqual(store.prune(), 0)
    }

    // MARK: - PasteboardImageReader

    func testReaderPrefersImageFileURLs() throws {
        let directory = try makeDirectory("files")
        let image = try makePNGFile(named: "screen.png", in: directory)
        let pasteboard = makePasteboard()
        pasteboard.writeObjects([image as NSURL])

        XCTAssertEqual(fileNames(PasteboardImageReader.content(of: pasteboard)), ["screen.png"])
    }

    /// Finder で画像以外をコピーすると、アイコンの TIFF も載る。そのアイコンを取り込まない。
    func testReaderDoesNotFallBackToIconOfNonImageFile() throws {
        let directory = try makeDirectory("files")
        let text = directory.appendingPathComponent("notes.txt")
        try Data("hello".utf8).write(to: text)
        let pasteboard = makePasteboard()
        let item = NSPasteboardItem()
        item.setString(text.absoluteString, forType: .fileURL)
        item.setData(try makeImageData(type: .tiff), forType: .tiff)
        pasteboard.writeObjects([item])

        XCTAssertEqual(PasteboardImageReader.content(of: pasteboard), .nonImageFiles)
    }

    func testReaderReturnsImageDataAndNilForText() throws {
        let png = try makeImageData(type: .png)
        let imagePasteboard = makePasteboard()
        imagePasteboard.setData(png, forType: .png)
        XCTAssertEqual(PasteboardImageReader.content(of: imagePasteboard), .imageData(png))

        let textPasteboard = makePasteboard()
        textPasteboard.setString("A1 spacing", forType: .string)
        XCTAssertNil(PasteboardImageReader.content(of: textPasteboard))
    }

    func testPastedImageURLsExplainsMissingImage() throws {
        let (vm, _) = try makeViewModel(mode: .single)

        XCTAssertThrowsError(try vm.pastedImageURLs(from: nil)) { error in
            XCTAssertEqual(error.localizedDescription,
                           "The clipboard does not contain an image. Copy a screenshot or an image, then paste again.")
        }
        XCTAssertThrowsError(try vm.pastedImageURLs(from: .nonImageFiles)) { error in
            XCTAssertTrue(error.localizedDescription.hasPrefix("The copied files are not images."))
        }
    }

    // MARK: - 取り込み規則

    func testPasteIntoEmptySingleProjectSetsSource() async throws {
        let (vm, store) = try makeViewModel(mode: .single)

        let urls = try vm.pastedImageURLs(from: .imageData(try makeImageData(type: .png)))
        try await vm.importImagesFollowingModeRules(urls)

        XCTAssertEqual(vm.project.mode, .single)
        XCTAssertEqual(vm.project.images.map(\.role), [.source])
        let path = try XCTUnwrap(vm.project.images.first?.path)
        XCTAssertTrue(path.hasPrefix(store.directoryURL.path), "貼り付けた画像はアプリ側の領域から取り込む")
        XCTAssertTrue(vm.hasUnsavedChanges)
    }

    func testPasteIntoBeforeAfterFillsNextEmptySlot() async throws {
        let (vm, _) = try makeViewModel(mode: .beforeAfter)

        try await vm.importImagesFollowingModeRules(try vm.pastedImageURLs(from: .imageData(try makeImageData(type: .png))))
        XCTAssertFalse(vm.importReplacesExistingImages(count: 1), "after が空いている間は差し替えにならない")
        try await vm.importImagesFollowingModeRules(try vm.pastedImageURLs(from: .imageData(try makeImageData(type: .png))))

        XCTAssertEqual(Set(vm.project.images.map(\.role)), [.before, .after])
        XCTAssertTrue(vm.importReplacesExistingImages(count: 1))
        XCTAssertTrue(vm.importReplacesExistingImages(count: 2))
    }

    func testPasteIntoVariantsAddsPanelsAndNeverAsksToReplace() async throws {
        let (vm, _) = try makeViewModel(mode: .variants)

        for _ in 0..<2 {
            XCTAssertFalse(vm.importReplacesExistingImages(count: 1))
            let urls = try vm.pastedImageURLs(from: .imageData(try makeImageData(type: .png)))
            try await vm.importImagesFollowingModeRules(urls)
        }

        XCTAssertEqual(vm.project.mode, .variants)
        XCTAssertEqual(vm.project.images.compactMap { $0.variant?.key }, ["v1", "v2"])
    }

    func testSingleReplacementIsDetectedAndKeepsAnnotations() async throws {
        let directory = try makeDirectory("files")
        let (vm, _) = try makeViewModel(mode: .single)
        XCTAssertFalse(vm.importReplacesExistingImages(count: 1))
        try await vm.importImagesFollowingModeRules([try makePNGFile(named: "old.png", in: directory)])
        vm.project.annotations = [annotation("A1")]

        XCTAssertTrue(vm.importReplacesExistingImages(count: 1))
        XCTAssertTrue(vm.importReplacesExistingImages(count: 2))
        let replacement = try makePNGFile(named: "new.png", in: directory, gray: 0.9)
        try await vm.importImagesFollowingModeRules([replacement])

        XCTAssertEqual(vm.project.images.map(\.path), [replacement.path])
        XCTAssertEqual(vm.project.annotations.map(\.id), ["A1"], "差し替えで注釈を失わない")
    }

    /// single に作業があるとき 2 枚の取り込みは before/after へ変換せず、理由付きで断る（ドロップと同じ）。
    func testTwoImagesIntoAnnotatedSingleAreRefusedWithoutChanges() async throws {
        let directory = try makeDirectory("files")
        let (vm, _) = try makeViewModel(mode: .single)
        try await vm.importImagesFollowingModeRules([try makePNGFile(named: "screen.png", in: directory)])
        vm.project.annotations = [annotation("A1")]
        let snapshot = vm.project

        do {
            try await vm.importImagesFollowingModeRules([
                try makePNGFile(named: "a.png", in: directory),
                try makePNGFile(named: "b.png", in: directory),
            ])
            XCTFail("作業のある single は変換しない")
        } catch PatchLensError.beforeAfterConversionBlocked {
        } catch {
            XCTFail("unexpected error: \(error)")
        }
        XCTAssertEqual(vm.project, snapshot)
    }

    func testNewProjectFromPastedImageStartsSingle() async throws {
        let (vm, _) = try makeViewModel(mode: .variants)

        let urls = try vm.pastedImageURLs(from: .imageData(try makeImageData(type: .tiff, dpi: 144)))
        try await vm.newProject(fromImagesAt: urls)

        XCTAssertEqual(vm.project.mode, .single)
        XCTAssertEqual(vm.project.images.first?.scale, 2.0)
        XCTAssertTrue(try XCTUnwrap(vm.project.images.first?.id).hasPrefix("Pasted Image "))
    }

    /// 貼り付けた画像を含むプロジェクトを保存すると、画像はパッケージへコピーされ、
    /// 書き出し領域の実体を消しても再度開ける（起動時の prune で失われない）。
    func testSavedProjectDoesNotDependOnPastedImageFile() async throws {
        let (vm, store) = try makeViewModel(mode: .single)
        let urls = try vm.pastedImageURLs(from: .imageData(try makeImageData(type: .png)))
        try await vm.importImagesFollowingModeRules(urls)
        let package = try makeDirectory("saved").appendingPathComponent("Pasted.patchlens", isDirectory: true)

        try vm.saveProject(to: package)
        try FileManager.default.removeItem(at: store.directoryURL)

        let reopened = ProjectViewModel()
        try reopened.openProject(at: package)
        XCTAssertNotNil(reopened.image(for: .source), "保存したパッケージだけで画像を表示できる")
    }

    // MARK: - Export 画像のコピー

    func testWriterPutsPNGDataAndFileURLOnPasteboard() throws {
        let directory = try makeDirectory("export")
        let png = directory.appendingPathComponent("annotated.png")
        let data = try makeImageData(type: .png)
        try data.write(to: png)
        let pasteboard = makePasteboard()
        pasteboard.setString("old", forType: .string)

        try PasteboardImageWriter.writePNG(at: png, to: pasteboard)

        XCTAssertEqual(pasteboard.data(forType: .png), data)
        XCTAssertEqual(pasteboard.string(forType: .fileURL).flatMap(URL.init(string:))?.resolvingSymlinksInPath().path,
                       png.resolvingSymlinksInPath().path)
        XCTAssertNil(pasteboard.string(forType: .string), "前の内容を残さない")
        XCTAssertEqual(fileNames(PasteboardImageReader.content(of: pasteboard)), ["annotated.png"],
                       "PatchLens 自身へ貼り戻すとファイルとして取り込める")
    }

    func testWriterRejectsMissingOrNonPNGFileAndKeepsClipboard() throws {
        let directory = try makeDirectory("export")
        let fake = directory.appendingPathComponent("annotated.png")
        try Data("not a png".utf8).write(to: fake)
        let pasteboard = makePasteboard()
        pasteboard.setString("keep me", forType: .string)

        XCTAssertThrowsError(try PasteboardImageWriter.writePNG(at: fake, to: pasteboard))
        XCTAssertThrowsError(try PasteboardImageWriter.writePNG(
            at: directory.appendingPathComponent("missing.png"), to: pasteboard))
        XCTAssertEqual(pasteboard.string(forType: .string), "keep me")
    }
}
