import Foundation
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers

struct ExportResult: Equatable {
    /// 出力一式をまとめたフォルダ（この直下に各ファイルがある）。Finder で開く対象。
    var folderURL: URL
    /// 入口となる README.md（エージェント/人間が最初に読む。読む順序と各ファイルの役割を記す）。
    var readmePath: URL
    /// 機械可読の消費契約 manifest.json（ファイル役割 / 読み順 / 座標系 / 矛盾時の正 / ID→rect）。
    /// README.md の機械可読版で、常に出力される。
    var manifestPath: URL
    var annotatedImagePath: URL
    var markdownPath: URL
    var annotationsJsonPath: URL
    /// Conformance Pass の conformance.md パス。フラグ OFF または verdict 空のときは nil
    /// （既存の 3 ファイル出力は不変に保つ）。
    var conformanceMarkdownPath: URL?
    /// ExportConfig.includeSourceImages が true のとき source-images/ にコピーされたパス群。
    /// フラグ OFF または対象画像なしのときは nil（docs/spec/09 §Export Package）。
    var sourceImageCopies: [URL]?
    /// 人間向け Markdown `human_summary.md`（docs/spec/18）。
    /// includeHumanReadable=false、または書き出し失敗時は nil。
    var humanSummaryPath: URL?
    /// 人間向け PNG `human_annotated.png`（docs/spec/18）。
    /// includeHumanReadable=false、または書き出し失敗時は nil。
    var humanAnnotatedImagePath: URL?
    /// 人間向け書き出しで発生したエラー（spec/18 §エラー処理: best-effort で LLM 向け Export を巻き添えにしない）。
    /// LLM 向けが成功し人間向けだけ失敗した場合に格納される。
    var humanReadableError: Error?

    // Custom Equatable: humanReadableError は Error なので == 比較不能。
    // 既存テストが ExportResult を等価比較するため、Error 同士は nil/非 nil の一致のみ照合する。
    static func == (lhs: ExportResult, rhs: ExportResult) -> Bool {
        lhs.folderURL == rhs.folderURL
            && lhs.readmePath == rhs.readmePath
            && lhs.manifestPath == rhs.manifestPath
            && lhs.annotatedImagePath == rhs.annotatedImagePath
            && lhs.markdownPath == rhs.markdownPath
            && lhs.annotationsJsonPath == rhs.annotationsJsonPath
            && lhs.conformanceMarkdownPath == rhs.conformanceMarkdownPath
            && lhs.sourceImageCopies == rhs.sourceImageCopies
            && lhs.humanSummaryPath == rhs.humanSummaryPath
            && lhs.humanAnnotatedImagePath == rhs.humanAnnotatedImagePath
            && (lhs.humanReadableError == nil) == (rhs.humanReadableError == nil)
    }
}

/// プロジェクトデータから LLM が解析しやすい最終出力を生成する。
/// SwiftUI ビューをそのまま画像化せず、ピクセル精度を制御できる専用 renderer とする（docs/spec/09）。
struct ExportRenderer {
    private let markdownRenderer = MarkdownRenderer()
    private let jsonRenderer = JSONRenderer()
    private let manifestRenderer = ManifestRenderer()
    private let sheetRenderer = SheetRenderer()
    /// エクスポート画像にのみ Redaction（マスク）を適用するヘルパー。
    private let redactionApplier = RedactionApplier()
    /// Conformance Pass 出力のゲート。OFF（既定）では conformance.md を一切書かない。
    private let featureFlags: FeatureFlags

    init(featureFlags: FeatureFlags = FeatureFlags()) {
        self.featureFlags = featureFlags
    }

    /// exportPackage が既にデコード済みのソース画像を下流（renderImage / renderHumanReadableImage /
    /// prepareScreenshot）へ受け渡すための入力種別。`.preloaded` は「渡された値が真実」であり、
    /// nil でも再デコードは行わない（= project にソース画像が無いと確定済みの意味）。
    private enum SourceImageInput {
        case decodeFromProject
        case preloaded(CGImage?)
    }

    func renderImage(project: ProjectDocument, config: ExportConfig) async throws -> CGImage {
        try await renderImage(project: project, config: config, source: .decodeFromProject)
    }

    private func renderImage(project: ProjectDocument, config: ExportConfig, source: SourceImageInput) async throws -> CGImage {
        guard config.outputWidth > 0, config.outputScale.isFinite else { throw PatchLensError.exportFailed }

        if config.template == .pixelDiff, canRenderPixelDiff(project) {
            return try renderPixelDiffImage(project: project, config: config)
        }

        let screenshot = try prepareScreenshot(project: project, config: config, source: source)
        guard let image = sheetRenderer.render(project: project, config: config, screenshot: screenshot) else {
            throw PatchLensError.exportFailed
        }
        return image
    }

    /// 人間向け PNG（`human_annotated.png`、docs/spec/18）を合成する。
    /// `renderImage` と同じ前処理パスを共有し、`SheetRenderer.renderHumanReadable` でラベル文字 / 配色
    /// / 吹き出し配置を切り替える。LLM 向け既存パスは無改変。
    func renderHumanReadableImage(project: ProjectDocument, config: ExportConfig) async throws -> CGImage {
        try await renderHumanReadableImage(project: project, config: config, source: .decodeFromProject)
    }

    private func renderHumanReadableImage(project: ProjectDocument, config: ExportConfig, source: SourceImageInput) async throws -> CGImage {
        guard config.outputWidth > 0, config.outputScale.isFinite else { throw PatchLensError.exportFailed }
        let screenshot = try prepareScreenshot(project: project, config: config, source: source)
        guard let image = sheetRenderer.renderHumanReadable(project: project, config: config, screenshot: screenshot) else {
            throw PatchLensError.exportFailed
        }
        return image
    }

    /// SheetRenderer.AnnotatedScreenshot を組み立てる共通前処理。
    /// renderImage（LLM 向け）と renderHumanReadableImage（人間向け）で共有する。
    /// docs/spec/05/06/16/18 のレイアウト分岐（single / beforeAfter / variants）を集約する。
    /// `source` が `.preloaded` のときは exportPackage が既にデコード済みの画像を渡しており、
    /// ここでは再デコードしない（同一ソースを 1 回のエクスポートで何度もディスクから読まないため）。
    private func prepareScreenshot(project: ProjectDocument, config: ExportConfig, source: SourceImageInput = .decodeFromProject) throws -> SheetRenderer.AnnotatedScreenshot {
        // 既定パスは docs/spec/05 の修正依頼シートを合成する。
        // ソース画像にマスク（Redaction）を焼き込んでから SheetRenderer に渡す。ソースファイルは不変。
        let rawSourceImage: CGImage?
        switch source {
        case .decodeFromProject: rawSourceImage = try loadSourceImage(from: project)
        case .preloaded(let image): rawSourceImage = image
        }
        // 読み込んだ画像（source、無ければ先頭の画像）に向けたマスクだけを焼き込む（docs/spec/07）。
        let sourceImage = try rawSourceImage.map {
            try redactionApplier.redacted($0, redactions: project.redactionsApplying(to: Self.sourceAsset(of: project)))
        }
        let imageSize: CGSize
        if let sourceImage {
            imageSize = CGSize(width: sourceImage.width, height: sourceImage.height)
        } else if let asset = project.images.first {
            imageSize = CGSize(width: max(1, asset.width), height: max(1, asset.height))
        } else {
            imageSize = CGSize(width: config.outputWidth, height: config.outputWidth)
        }

        // beforeAfter モードでは before/after 画像も読み込み、3 ゾーンレイアウト（spec 06）を描く。
        // 画像が揃わない場合は SheetRenderer 側で single レイアウトにフォールバックする。
        // マスクは画像ごとに選ぶ: パネルで描いたマスクはその画像だけ、画像指定の無いマスクは全画像へ。
        if project.mode == .variants {
            // variants モード: 各 variant パネル画像を読み込み、マスク適用して SheetRenderer に渡す
            // （docs/spec/16）。これを渡さないと variantsCapable=false となり single へフォールバックし、
            // パネルも correspondence のパネル描画も出力に反映されない。
            let variantImages = try loadVariantImages(from: project)
            if let first = variantImages.first?.image {
                return SheetRenderer.AnnotatedScreenshot(
                    image: first,
                    imageSize: CGSize(width: first.width, height: first.height),
                    variantImages: variantImages
                )
            }
            return SheetRenderer.AnnotatedScreenshot(image: sourceImage, imageSize: imageSize)
        }
        if project.mode == .beforeAfter,
           let rawBefore = try? loadImage(role: .before, from: project),
           let rawAfter = try? loadImage(role: .after, from: project) {
            // 画像が読めないときは single レイアウトへフォールバックするが（try?）、
            // Redaction の失敗はフォールバックせずエクスポートを止める（PII 漏えい防止）。
            let beforeImage = try redactionApplier.redacted(rawBefore, redactions: maskRedactions(for: .before, in: project))
            let afterImage = try redactionApplier.redacted(rawAfter, redactions: maskRedactions(for: .after, in: project))
            return SheetRenderer.AnnotatedScreenshot(
                image: sourceImage ?? afterImage,
                imageSize: imageSize,
                beforeImage: beforeImage,
                beforeImageSize: CGSize(width: beforeImage.width, height: beforeImage.height),
                afterImage: afterImage,
                afterImageSize: CGSize(width: afterImage.width, height: afterImage.height)
            )
        }
        return SheetRenderer.AnnotatedScreenshot(image: sourceImage, imageSize: imageSize)
    }

    private func renderPixelDiffImage(project: ProjectDocument, config: ExportConfig) throws -> CGImage {
        let beforeImage = try redactionApplier.redacted(loadImage(role: .before, from: project), redactions: maskRedactions(for: .before, in: project))
        let afterImage = try redactionApplier.redacted(loadImage(role: .after, from: project), redactions: maskRedactions(for: .after, in: project))
        let sourceWidth = CGFloat(beforeImage.width) + CGFloat(afterImage.width)
        let sourceHeight = max(beforeImage.height, afterImage.height)
        let requestedScale = CGFloat(min(config.outputWidth, SheetRenderer.maximumOutputDimension)) / sourceWidth
        let scale = min(requestedScale, CGFloat(SheetRenderer.maximumOutputDimension) / CGFloat(sourceHeight))
        guard let measuredWidth = Int(exactly: (sourceWidth * scale).rounded()),
              let measuredHeight = Int(exactly: (CGFloat(sourceHeight) * scale).rounded(.down)) else {
            throw PatchLensError.exportFailed
        }
        let outputWidth = max(1, measuredWidth)
        let outputHeight = max(1, measuredHeight)

        guard let context = makeContext(width: outputWidth, height: outputHeight) else {
            throw PatchLensError.exportFailed
        }

        context.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: outputWidth, height: outputHeight))

        let beforeRect = CGRect(
            x: 0,
            y: 0,
            width: CGFloat(beforeImage.width) * scale,
            height: CGFloat(beforeImage.height) * scale
        )
        let afterRect = CGRect(
            x: beforeRect.maxX,
            y: 0,
            width: CGFloat(afterImage.width) * scale,
            height: CGFloat(afterImage.height) * scale
        )
        context.draw(beforeImage, in: beforeRect)
        context.draw(afterImage, in: afterRect)

        guard let image = context.makeImage() else { throw PatchLensError.exportFailed }
        return image
    }

    private func canRenderPixelDiff(_ project: ProjectDocument) -> Bool {
        let hasPair = project.mode == .beforeAfter || (
            project.images.contains { $0.role == .before } &&
            project.images.contains { $0.role == .after }
        )
        guard hasPair else { return false }
        // before/after 両画像が実際に読めるときだけ pixelDiff を選ぶ。
        // 読めない場合は throw でエクスポート全体を失敗させず、通常レイアウトへフォールバックする。
        return (try? loadImage(role: .before, from: project)) != nil
            && (try? loadImage(role: .after, from: project)) != nil
    }

    func renderMarkdown(project: ProjectDocument) throws -> String {
        try markdownRenderer.render(
            project: project,
            imageSize: resolveImageSize(from: project),
            scale: resolveSourceScale(from: project)
        )
    }

    func renderJSON(project: ProjectDocument) throws -> Data {
        try jsonRenderer.render(project: project, imageSize: resolveImageSize(from: project))
    }

    func exportPackage(project: ProjectDocument, config: ExportConfig, to directory: URL) async throws -> ExportResult {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)

        let annotatedImagePath = directory.appendingPathComponent("annotated.png")
        let markdownPath = directory.appendingPathComponent("instructions.md")
        let annotationsJsonPath = directory.appendingPathComponent("annotations.json")

        // ソース画像を 1 回だけデコードし、寸法計算（markdown/json）と実際の画像合成（renderImage /
        // renderHumanReadableImage）の両方へ使い回す。以前はそれぞれが独自に loadSourceImage を
        // 呼んでいたため、同じファイルを最大 3 回デコードしていた。
        let decodedSourceImage = try loadSourceImage(from: project)
        let imageSize = Self.imageSize(decoded: decodedSourceImage, images: project.images)

        let image = try await renderImage(project: project, config: config, source: .preloaded(decodedSourceImage))
        try writePNG(image, to: annotatedImagePath)
        try markdownRenderer.render(project: project, imageSize: imageSize, scale: resolveSourceScale(from: project))
            .write(to: markdownPath, atomically: true, encoding: .utf8)
        try jsonRenderer.render(project: project, imageSize: imageSize)
            .write(to: annotationsJsonPath, options: .atomic)

        // Conformance Pass: フラグ ON かつ verdict が存在するときだけ conformance.md を追加する。
        // OFF または verdict 空のときは既存 3 ファイル出力と完全に同一（byte-identical）。
        var conformanceMarkdownPath: URL?
        if featureFlags.conformancePass, !project.verdicts.isEmpty {
            let path = directory.appendingPathComponent("conformance.md")
            try markdownRenderer.renderConformance(project: project)
                .write(to: path, atomically: true, encoding: .utf8)
            conformanceMarkdownPath = path
        }

        // Source image copies: ExportConfig.includeSourceImages が true のとき
        // source-images/ サブディレクトリへ各 ImageAsset をコピーする（docs/spec/09 §Export Package）。
        // ファイル名は role に対応: source → source.png / before → before.png / after → after.png。
        // variants モードは全画像が role=source のため、variant キーで区別した
        // variant-<key>.png を使う（role 名だけだと全コピーが source.png に潰し合う）。
        // ファイルが存在しない asset はスキップし、残りのコピーを続行する（best-effort）。
        var sourceImageCopies: [URL]?
        // 実 export は同梱 OFF / 全欠落でも空配列を出し、受領側のファイル名推測を止める。
        var sourceImageMappings: [ManifestRenderer.ManifestSourceImage] = []
        let canonicalSourceRefs = canonicalSourceImageReferences(in: project)
        if config.includeSourceImages {
            let sourceImagesDir = directory.appendingPathComponent("source-images")
            try FileManager.default.createDirectory(at: sourceImagesDir, withIntermediateDirectories: true)
            var copies: [URL] = []
            var usedFilenames: Set<String> = []
            for (index, asset) in project.images.enumerated() {
                let srcURL = URL(fileURLWithPath: asset.path)
                guard FileManager.default.fileExists(atPath: srcURL.path) else { continue }
                var filename: String
                if let variant = asset.variant {
                    filename = "variant-\(Self.sanitizeVariantKey(variant.key)).png"
                } else {
                    switch asset.role {
                    case .source: filename = "source.png"
                    case .before: filename = "before.png"
                    case .after:  filename = "after.png"
                    }
                }
                // 同名衝突（重複 role / sanitize 後に同名になった variant キー）は連番で一意化し、
                // 先のコピーを後のコピーが上書きしないようにする。
                if usedFilenames.contains(Self.filenameComparisonKey(filename)) {
                    let base = (filename as NSString).deletingPathExtension
                    var counter = 2
                    while usedFilenames.contains(Self.filenameComparisonKey("\(base)-\(counter).png")) { counter += 1 }
                    filename = "\(base)-\(counter).png"
                }
                // macOS の標準的なボリュームでは大文字・小文字だけの違いも同名になる。
                usedFilenames.insert(Self.filenameComparisonKey(filename))
                let destURL = sourceImagesDir.appendingPathComponent(filename)
                guard let source = CGImageSourceCreateWithURL(srcURL as CFURL, nil) else { continue }
                // この画像に向けたマスクだけを焼き込む。どのマスクも当たらない PNG は原本のバイト列を保つ。
                let assetRedactions = project.redactionsApplying(to: asset)
                if assetRedactions.isEmpty,
                   CGImageSourceGetType(source) as String? == UTType.png.identifier {
                    // PNG は元のバイト列を保つが、シンボリックリンク自体はコピーしない。
                    // 出力先だけを渡しても読める自己完結した通常ファイルにする。
                    try Data(contentsOf: srcURL).write(to: destURL, options: .atomic)
                } else {
                    // JPEG / TIFF 等は拡張子だけ変えず PNG へ変換する。
                    // Redaction があるときは常にマスクを焼き込み、適用失敗は伝播する。
                    guard let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else {
                        continue
                    }
                    let masked = try redactionApplier.redacted(image, redactions: assetRedactions)
                    try writePNG(masked, to: destURL)
                }
                copies.append(destURL)
                if let imageRef = canonicalSourceRefs[index],
                   let mapping = sourceImageMapping(for: imageRef, copiedTo: destURL) {
                    sourceImageMappings.append(mapping)
                }
            }
            if !copies.isEmpty { sourceImageCopies = copies }
        }

        // 人間向け Export（docs/spec/18）: includeHumanReadable=true のときだけ並出力する。
        // 失敗は best-effort で握る — LLM 向け出力を巻き添えにしないために `humanReadableError` に格納し、
        // ExportResult 全体は LLM 向け成功として返す（spec/18 §エラー処理）。
        var humanSummaryPath: URL?
        var humanAnnotatedImagePath: URL?
        var humanReadableError: Error?
        if config.includeHumanReadable {
            let imagePath = directory.appendingPathComponent("human_annotated.png")
            let mdPath = directory.appendingPathComponent("human_summary.md")
            do {
                let humanImage = try await renderHumanReadableImage(project: project, config: config, source: .preloaded(decodedSourceImage))
                try writePNG(humanImage, to: imagePath)
                humanAnnotatedImagePath = imagePath
            } catch {
                humanReadableError = error
            }
            do {
                let summary = try HumanSummaryRenderer().render(project: project, imageSize: imageSize)
                try summary.write(to: mdPath, atomically: true, encoding: .utf8)
                humanSummaryPath = mdPath
            } catch {
                // 既に PNG 側のエラーがあれば上書きしない（最初のエラーを保持）。
                if humanReadableError == nil { humanReadableError = error }
            }
        }

        let hasConformance = conformanceMarkdownPath != nil
        let hasSourceImages = sourceImageCopies != nil
        // 人間向け 2 ファイルは best-effort で片方だけ成功し得るため、manifest には個別に存在を伝える。
        let hasHumanSummary = humanSummaryPath != nil
        let hasHumanAnnotatedImage = humanAnnotatedImagePath != nil

        // manifest.json: 機械可読の消費契約。常に出力する（README.md の機械可読版）。
        // 実際に書き出したファイルに合わせて files / readOrder を構成する。
        let manifestPath = directory.appendingPathComponent("manifest.json")
        let sourceScale = resolveSourceScale(from: project) ?? 1
        try manifestRenderer.render(
            project: project,
            imageSize: imageSize,
            scale: sourceScale,
            hasConformance: hasConformance,
            hasSourceImages: hasSourceImages,
            hasHumanSummary: hasHumanSummary,
            hasHumanAnnotatedImage: hasHumanAnnotatedImage,
            sourceImages: sourceImageMappings
        ).write(to: manifestPath, options: .atomic)

        // README.md: フォルダの入口。どのファイルが書かれたかを見て役割と読む順序を記す（self-describing）。
        let readmePath = directory.appendingPathComponent("README.md")
        try readmeText(project: project,
                       hasConformance: hasConformance,
                       hasSourceImages: hasSourceImages,
                       hasHumanSummary: hasHumanSummary,
                       hasHumanAnnotatedImage: hasHumanAnnotatedImage)
            .write(to: readmePath, atomically: true, encoding: .utf8)

        return ExportResult(
            folderURL: directory,
            readmePath: readmePath,
            manifestPath: manifestPath,
            annotatedImagePath: annotatedImagePath,
            markdownPath: markdownPath,
            annotationsJsonPath: annotationsJsonPath,
            conformanceMarkdownPath: conformanceMarkdownPath,
            sourceImageCopies: sourceImageCopies,
            humanSummaryPath: humanSummaryPath,
            humanAnnotatedImagePath: humanAnnotatedImagePath,
            humanReadableError: humanReadableError
        )
    }

    /// 描画が使う画像だけを、モードの座標参照へ結び付ける。
    /// 古い文書などに重複 role / モード外の画像があってもコピーは残すが、対応表を曖昧にしない。
    /// index で選ぶことで同じ ID の画像も区別し、先頭画像が欠落しても後続へ付け替えない。
    private func canonicalSourceImageReferences(in project: ProjectDocument) -> [Int: ImageRef] {
        switch project.mode {
        case .single:
            guard let index = project.images.firstIndex(where: { $0.role == .source })
                ?? project.images.indices.first else { return [:] }
            return [index: ImageRef(kind: .role, value: ImageAsset.Role.source.rawValue)]
        case .beforeAfter:
            var references: [Int: ImageRef] = [:]
            for role in [ImageAsset.Role.before, .after] {
                if let index = project.images.firstIndex(where: { $0.role == role }) {
                    references[index] = ImageRef(kind: .role, value: role.rawValue)
                }
            }
            return references
        case .variants:
            let keys = project.images.compactMap { $0.variant?.key }
            let counts = Dictionary(grouping: keys, by: { $0 }).mapValues { $0.count }
            var references: [Int: ImageRef] = [:]
            for (index, asset) in project.images.enumerated() {
                guard let key = asset.variant?.key, !key.isEmpty, counts[key] == 1 else { continue }
                references[index] = ImageRef(kind: .variant, value: key)
            }
            return references
        }
    }

    /// 元の ImageAsset の寸法は、外部画像の変更などで古くなり得る。
    /// マスク・形式変換を終えた実ファイルの metadata から、追加の画素デコードなしで取得する。
    /// 寸法を確定できないコピーは対応表へ載せず、受領側が別画像へ推測しないようにする。
    private func sourceImageMapping(
        for imageRef: ImageRef,
        copiedTo url: URL
    ) -> ManifestRenderer.ManifestSourceImage? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? Int,
              let height = properties[kCGImagePropertyPixelHeight] as? Int,
              width > 0, height > 0 else { return nil }
        return ManifestRenderer.ManifestSourceImage(
            imageRef: imageRef, file: "source-images/\(url.lastPathComponent)",
            width: width, height: height
        )
    }

    /// エクスポート出力をまとめるフォルダ名を返す。`<sanitizedTitle>_<yyyy-MM-dd_HHmm>`。
    /// タイムスタンプ付きで再エクスポートが非破壊（毎回別フォルダ）になる。
    static func exportFolderName(for project: ProjectDocument, date: Date = Date()) -> String {
        let base = sanitizeFolderBase(project.title.trimmingCharacters(in: .whitespacesAndNewlines))
        let fmt = DateFormatter()
        fmt.locale = Locale(identifier: "en_US_POSIX")
        fmt.dateFormat = "yyyy-MM-dd_HHmm"
        return "\(base)_\(fmt.string(from: date))"
    }

    /// 単なる小文字化では拾えない Σ / ς 等も、同名ファイルとして衝突検出する。
    private static func filenameComparisonKey(_ filename: String) -> String {
        filename.folding(options: .caseInsensitive, locale: Locale(identifier: "en_US_POSIX"))
    }

    /// variant キーをファイル名に安全な形へ正規化する（パス区切り・予約文字・空白を `-` に置換）。
    /// 空キーは "unnamed" にフォールバックする。source-images/ の variant-<key>.png で使う。
    private static func sanitizeVariantKey(_ key: String) -> String {
        let invalid = CharacterSet(charactersIn: "/\\:?%*|\"<>.").union(.whitespacesAndNewlines)
        let mapped = String(String.UnicodeScalarView(
            key.unicodeScalars.map { invalid.contains($0) ? Unicode.Scalar("-") : $0 }))
        let collapsed = mapped.split(separator: "-", omittingEmptySubsequences: true).joined(separator: "-")
        return collapsed.isEmpty ? "unnamed" : collapsed
    }

    /// タイトル由来部分の上限（分解形 UTF-8 のバイト数）。ファイル名の上限 255 に対し、
    /// `_yyyy-MM-dd_HHmm` と再出力時の `_<n>` 接尾辞を足しても収まる余裕を残す。
    static let maxFolderBaseBytes = 200

    /// フォルダ名に使えない文字（パス区切り・予約文字・空白・制御文字）を `-` に置換し、連続をまとめる。
    /// 先頭の `.` は Finder で不可視のフォルダになるため除き、長いタイトルは文字境界で切り詰める。
    private static func sanitizeFolderBase(_ s: String) -> String {
        let fallback = "Untitled"
        guard !s.isEmpty else { return fallback }
        // `.controlCharacters` は ZWJ 等の書式文字も含み、絵文字を分断するため C0/C1 だけを置換する。
        let invalid = CharacterSet(charactersIn: "/\\:?%*|\"<>")
            .union(.whitespacesAndNewlines)
            .union(CharacterSet(charactersIn: Unicode.Scalar(UInt8(0x00))...Unicode.Scalar(UInt8(0x1F))))
            .union(CharacterSet(charactersIn: Unicode.Scalar(UInt8(0x7F))...Unicode.Scalar(UInt8(0x9F))))
        let mapped = String(String.UnicodeScalarView(
            s.unicodeScalars.map { invalid.contains($0) ? Unicode.Scalar("-") : $0 }))
        let collapsed = mapped.split(separator: "-", omittingEmptySubsequences: true).joined(separator: "-")
            .drop(while: { $0 == "." || $0 == "-" })
        // HFS+ は分解形で保存するため、分解形の長さで測る（APFS の UTF-8 上限より厳しい側）。
        var truncated = ""
        var byteCount = 0
        for character in collapsed {
            let bytes = String(character).decomposedStringWithCanonicalMapping.utf8.count
            guard byteCount + bytes <= maxFolderBaseBytes else { break }
            truncated.append(character)
            byteCount += bytes
        }
        let trimmed = truncated.hasSuffix("-") ? String(truncated.dropLast()) : truncated
        return trimmed.isEmpty ? fallback : trimmed
    }

    /// 入口 README.md の本文。エージェントが最初に読む前提で、読む順序と各ファイルの役割を英語で記す。
    /// 人間向けファイルがあるときだけ末尾に「For design reviewers」節を追加する（docs/spec/18）。
    /// 両方とも未出力のときは節ごと省略し、既存の byte-identical を維持する。
    private func readmeText(project: ProjectDocument,
                            hasConformance: Bool,
                            hasSourceImages: Bool,
                            hasHumanSummary: Bool = false,
                            hasHumanAnnotatedImage: Bool = false) -> String {
        // 見出し行に埋め込むため改行を空白へ畳む。改行が残ると後続行が「Read in this order」などの
        // 偽セクションや箇条書きとして解釈される（docs/spec/09 自由文の正規化）。
        let title = project.title.components(separatedBy: .newlines).joined(separator: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let heading = title.isEmpty ? "PatchLens Export" : "\(title) — PatchLens Export"

        let modeLine: String
        switch project.mode {
        case .single:
            modeLine = "Mode: single — one target screenshot with annotations."
        case .beforeAfter:
            modeLine = "Mode: before/after — a before/after pair; annotations reference before and after regions."
        case .variants:
            modeLine = "Mode: variants — multiple platform variants (e.g. Web/App) shown side by side. "
                + "One annotation ID can span variants, and correspondences (C1 …) link a reference region "
                + "to a target region across images."
        }

        var files = [
            "- `manifest.json` — machine-readable consumption contract (file roles, read order, coordinate system, conflict resolution, ID→rect map).",
            "- `instructions.md` — LLM-facing change instructions (start here).",
            "- `annotated.png` — the screenshot with annotations burned in for visual reference; IDs match `instructions.md`.",
            "- `annotations.json` — structured annotation data (rects in image pixels, origin top-left)."
        ]
        if hasConformance { files.append("- `conformance.md` — conformance verdicts for the requested changes.") }
        if hasSourceImages { files.append("- `source-images/` — original, un-annotated screenshots.") }

        var lines = [
            "# \(heading)",
            "",
            "This folder is a UI change request compiled for a coding agent. The annotations are the single",
            "source of truth; the image, Markdown, and JSON are all rendered from the same data.",
            "",
            "## Read in this order",
            "1. `manifest.json` — machine-readable contract: which files exist, the read order, the coordinate",
            "   system, and which file wins on conflict. Agents should parse this first.",
            "2. `instructions.md` — the change instructions. Each item has a stable ID (A1, A2 …). Items under",
            "   \"Do not change\" are constraints and must be preserved.",
            "3. `annotated.png` — visual reference; annotation IDs match `instructions.md`.",
            "4. `annotations.json` — exact geometry, if you need precise coordinates."
        ]
        // manifest.json の readOrder と同じく、conformance.md があるときだけ読み順の最後に加える。
        if hasConformance {
            lines.append("5. `conformance.md` — conformance verdicts for the requested changes.")
        }
        lines.append("")
        lines.append("## Files")
        lines.append(contentsOf: files)
        lines.append("")
        lines.append("## Mode")
        lines.append(modeLine)
        lines.append("")
        // 人間向け節は spec/18 §README.md からの導線。両ファイルとも出力されなかったときは
        // 節ごと省略して既存 README の byte-identical を維持する。
        if hasHumanSummary || hasHumanAnnotatedImage {
            lines.append("## For design reviewers (optional)")
            if hasHumanSummary {
                lines.append("- `human_summary.md` — 日本語のレビュー用サマリー。")
            }
            if hasHumanAnnotatedImage {
                lines.append("- `human_annotated.png` — 日本語ラベル入りのレビュー用画像。")
            }
            lines.append("")
        }
        lines.append("Generated by PatchLens.")
        return lines.joined(separator: "\n") + "\n"
    }

    /// ソース画像の実ピクセル寸法を返す。ファイルが存在すれば CGImage から取得し、
    /// なければ ImageAsset のメタデータを使う。どちらもなければ .zero。
    private func resolveImageSize(from project: ProjectDocument) -> CGSize {
        // loadSourceImage returns CGImage? (nil when file absent), so try? gives CGImage??.
        // flatMap collapses the double Optional to CGImage?.
        let decoded = (try? loadSourceImage(from: project)).flatMap { $0 }
        return Self.imageSize(decoded: decoded, images: project.images)
    }

    /// 既にデコード済みの（あるいは存在しない）ソース画像から寸法を解決する共通ロジック。
    /// デコードは一切行わない — `resolveImageSize` と exportPackage の両方から、同じフォールバック順
    /// （decoded → asset メタデータ → .zero）で呼べるように切り出したもの。
    private static func imageSize(decoded: CGImage?, images: [ImageAsset]) -> CGSize {
        if let decoded {
            return CGSize(width: decoded.width, height: decoded.height)
        }
        if let asset = images.first {
            return CGSize(width: max(1, asset.width), height: max(1, asset.height))
        }
        return .zero
    }

    /// ソース画像の論理→ピクセル倍率。images が空なら「不明」として nil を返す
    /// （manifest.json の image.scale と同じ選択規則 — role=source を優先し、無ければ先頭の asset）。
    private func resolveSourceScale(from project: ProjectDocument) -> Double? {
        project.images.first(where: { $0.role == .source })?.scale ?? project.images.first?.scale
    }

    /// ソース画像を実際に CGImageSource でデコードした回数。テストが「同一エクスポート内で
    /// 何度ディスクデコードが走ったか」を検証するための計装で、本体ロジックには影響しない。
    /// テスト側で使う前に `ExportRenderer.sourceImageDecodeCount = 0` にリセットすること。
    static var sourceImageDecodeCount = 0

    /// `loadSourceImage` が読む画像（role=source、無ければ先頭の画像）。マスクの適用先の判定にも使う。
    private static func sourceAsset(of project: ProjectDocument) -> ImageAsset? {
        project.images.first(where: { $0.role == .source }) ?? project.images.first
    }

    /// `role` の画像（before / after）へ焼き込むマスク。
    private func maskRedactions(for role: ImageAsset.Role, in project: ProjectDocument) -> [Redaction] {
        project.redactionsApplying(to: project.images.first(where: { $0.role == role }))
    }

    private func loadSourceImage(from project: ProjectDocument) throws -> CGImage? {
        guard let asset = Self.sourceAsset(of: project) else {
            return nil
        }
        let url = URL(fileURLWithPath: asset.path)
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else {
            throw PatchLensError.imageLoadFailed
        }
        Self.sourceImageDecodeCount += 1
        return image
    }

    /// variants モードの各パネル画像を images 配列順で読み込み、Redaction を適用して返す（docs/spec/16）。
    /// ファイルが存在しない / 読めない asset はスキップする（best-effort）。
    private func loadVariantImages(from project: ProjectDocument) throws -> [(asset: ImageAsset, image: CGImage)] {
        try project.images.compactMap { asset in
            guard asset.variant != nil else { return nil }
            let url = URL(fileURLWithPath: asset.path)
            guard FileManager.default.fileExists(atPath: url.path),
                  let source = CGImageSourceCreateWithURL(url as CFURL, nil),
                  let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else {
                return nil
            }
            let masked = try redactionApplier.redacted(image, redactions: project.redactionsApplying(to: asset))
            return (asset: asset, image: masked)
        }
    }

    private func loadImage(role: ImageAsset.Role, from project: ProjectDocument) throws -> CGImage {
        guard let asset = project.images.first(where: { $0.role == role }) else {
            throw PatchLensError.imageLoadFailed
        }
        let url = URL(fileURLWithPath: asset.path)
        guard FileManager.default.fileExists(atPath: url.path),
              let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else {
            throw PatchLensError.imageLoadFailed
        }
        return image
    }

    private func makeContext(width: Int, height: Int) -> CGContext? {
        let colorSpace = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        return CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        )
    }

    private func writePNG(_ image: CGImage, to url: URL) throws {
        // エンコード完了後に置き換え、失敗時に既存画像やリンク先を途中まで書き換えない。
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(
            data as CFMutableData,
            UTType.png.identifier as CFString,
            1,
            nil
        ) else {
            throw PatchLensError.fileWriteFailed(url)
        }
        CGImageDestinationAddImage(destination, image, nil)
        guard CGImageDestinationFinalize(destination) else {
            throw PatchLensError.fileWriteFailed(url)
        }
        try (data as Data).write(to: url, options: .atomic)
    }
}
