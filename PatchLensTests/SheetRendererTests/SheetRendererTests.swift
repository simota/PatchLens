import XCTest
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers
@testable import PatchLens

/// SheetRenderer / ExportRenderer.renderImage (default path) のテスト（docs/spec/05 / 09）。
final class SheetRendererTests: XCTestCase {

    // MARK: - Helpers (shared with MVPAcceptanceTests style)

    private func makeFixturePNG(width: Int, height: Int) throws -> URL {
        let cs = CGColorSpace(name: CGColorSpace.sRGB)!
        let ctx = CGContext(
            data: nil, width: width, height: height,
            bitsPerComponent: 8, bytesPerRow: 0, space: cs,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        )!
        ctx.setFillColor(CGColor(red: 0.2, green: 0.5, blue: 0.9, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
        let image = ctx.makeImage()!
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("sheet-fixture-\(width)x\(height)-\(UUID().uuidString).png")
        let dest = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil)!
        CGImageDestinationAddImage(dest, image, nil)
        guard CGImageDestinationFinalize(dest) else {
            throw NSError(domain: "fixture", code: 1)
        }
        return url
    }

    /// source 画像 + confirmed 注釈 2 件（うち 1 件は doNotChange=true）を含むプロジェクトを構築する。
    private func sampleProject(imagePath: String) -> ProjectDocument {
        var project = ProjectDocument.empty()
        project.title = "Sheet Test"
        project.goal = "Fix button spacing"
        project.images = [
            ImageAsset(id: "src", role: .source, path: imagePath,
                       width: 800, height: 600, scale: 1.0, alignmentOffset: nil)
        ]
        project.annotations = [
            Annotation(
                id: "A1", type: .spacing, mode: .single,
                targetRect: RectValue(x: 100, y: 120, width: 200, height: 48),
                beforeRect: nil, afterRect: nil, callout: nil,
                instruction: "Move button down 24px.",
                before: nil, after: nil, priority: .high,
                classification: nil, doNotChange: false, tags: [], status: .confirmed
            ),
            Annotation(
                id: "A2", type: .constraint, mode: .single,
                targetRect: RectValue(x: 0, y: 0, width: 120, height: 40),
                beforeRect: nil, afterRect: nil, callout: nil,
                instruction: "Do not change the logo.",
                before: nil, after: nil, priority: .medium,
                classification: nil, doNotChange: true, tags: [], status: .confirmed
            )
        ]
        return project
    }

    // MARK: - SheetRenderer.render: pixel width == round(outputWidth * outputScale)

    func testSheetRenderer_OutputWidthMatchesConfig() throws {
        let url = try makeFixturePNG(width: 800, height: 600)
        let project = sampleProject(imagePath: url.path)
        var config = ExportConfig.default
        config.outputWidth = 1440
        // outputScale defaults to 2.0 → expected pixel width = 1440 * 2 = 2880

        let sourceImage: CGImage
        let imgSource = CGImageSourceCreateWithURL(url as CFURL, nil)!
        sourceImage = CGImageSourceCreateImageAtIndex(imgSource, 0, nil)!
        let imageSize = CGSize(width: sourceImage.width, height: sourceImage.height)
        let screenshot = SheetRenderer.AnnotatedScreenshot(image: sourceImage, imageSize: imageSize)

        let result = SheetRenderer().render(project: project, config: config, screenshot: screenshot)

        let expectedWidth = Int((Double(config.outputWidth) * config.outputScale).rounded())
        XCTAssertNotNil(result, "SheetRenderer.render must return a non-nil CGImage")
        XCTAssertEqual(result?.width, expectedWidth,
                       "output pixel width must equal round(outputWidth * outputScale)")
        XCTAssertGreaterThan(result?.height ?? 0, 0, "output height must be positive")
    }

    func testSheetRenderer_OutputWidthMatchesConfig_DifferentWidth() throws {
        let url = try makeFixturePNG(width: 400, height: 300)
        var project = sampleProject(imagePath: url.path)
        project.images[0] = ImageAsset(id: "src", role: .source, path: url.path,
                                       width: 400, height: 300, scale: 1.0, alignmentOffset: nil)
        var config = ExportConfig.default
        config.outputWidth = 800
        // outputScale defaults to 2.0 → expected pixel width = 800 * 2 = 1600

        let imgSource = CGImageSourceCreateWithURL(url as CFURL, nil)!
        let sourceImage = CGImageSourceCreateImageAtIndex(imgSource, 0, nil)!
        let screenshot = SheetRenderer.AnnotatedScreenshot(
            image: sourceImage,
            imageSize: CGSize(width: 400, height: 300)
        )

        let result = SheetRenderer().render(project: project, config: config, screenshot: screenshot)

        let expectedWidth = Int((Double(config.outputWidth) * config.outputScale).rounded())
        XCTAssertEqual(result?.width, expectedWidth)
        XCTAssertGreaterThan(result?.height ?? 0, 0)
    }

    // MARK: - SheetRenderer.render: text-shape annotations carry an ID badge

    /// shape=.text の注釈（instruction あり / 空の両方）が描画パスを通り、出力を生成すること。
    /// 空 instruction でも ID バッジのみで描かれ、チップ描画を skip しても落ちない（docs/spec/05）。
    func testSheetRenderer_TextShapeAnnotations_ProduceOutput() throws {
        let url = try makeFixturePNG(width: 800, height: 600)
        var project = sampleProject(imagePath: url.path)
        project.annotations = [
            Annotation(
                id: "A1", type: .note, mode: .single,
                targetRect: RectValue(x: 100, y: 120, width: 0, height: 0),
                beforeRect: nil, afterRect: nil, callout: nil,
                instruction: "Add a hint label here.",
                before: nil, after: nil, priority: .medium,
                classification: nil, doNotChange: false, tags: [], status: .confirmed,
                shape: .text
            ),
            Annotation(
                id: "A2", type: .note, mode: .single,
                targetRect: RectValue(x: 300, y: 200, width: 0, height: 0),
                beforeRect: nil, afterRect: nil, callout: nil,
                instruction: "",
                before: nil, after: nil, priority: .low,
                classification: nil, doNotChange: false, tags: [], status: .confirmed,
                shape: .text
            )
        ]
        let config = ExportConfig.default

        let imgSource = CGImageSourceCreateWithURL(url as CFURL, nil)!
        let sourceImage = CGImageSourceCreateImageAtIndex(imgSource, 0, nil)!
        let screenshot = SheetRenderer.AnnotatedScreenshot(
            image: sourceImage,
            imageSize: CGSize(width: 800, height: 600)
        )

        let result = SheetRenderer().render(project: project, config: config, screenshot: screenshot)

        XCTAssertNotNil(result, "text-shape annotations must render (ID badge path) without producing nil")
        XCTAssertGreaterThan(result?.width ?? 0, 0)
        XCTAssertGreaterThan(result?.height ?? 0, 0)
    }

    // MARK: - SheetRenderer.render: nil source image still produces output

    func testSheetRenderer_NilSourceImageProducesOutput() throws {
        let url = try makeFixturePNG(width: 800, height: 600)
        let project = sampleProject(imagePath: url.path)
        var config = ExportConfig.default
        config.outputWidth = 1440
        // outputScale defaults to 2.0 → expected pixel width = 1440 * 2 = 2880

        // Pass nil image (SheetRenderer must still render the layout)
        let screenshot = SheetRenderer.AnnotatedScreenshot(image: nil, imageSize: CGSize(width: 800, height: 600))

        let result = SheetRenderer().render(project: project, config: config, screenshot: screenshot)

        let expectedWidth = Int((Double(config.outputWidth) * config.outputScale).rounded())
        XCTAssertNotNil(result)
        XCTAssertEqual(result?.width, expectedWidth)
        XCTAssertGreaterThan(result?.height ?? 0, 0)
    }

    // MARK: - ExportRenderer.renderImage default (codingAgentPatch) path

    func testExportRenderer_DefaultPath_WidthAndHeight() async throws {
        let url = try makeFixturePNG(width: 800, height: 600)
        let project = sampleProject(imagePath: url.path)
        var config = ExportConfig.default
        config.template = .codingAgentPatch
        config.outputWidth = 1440
        // outputScale defaults to 2.0 → expected pixel width = 1440 * 2 = 2880

        let image = try await ExportRenderer().renderImage(project: project, config: config)

        let expectedWidth = Int((Double(config.outputWidth) * config.outputScale).rounded())
        XCTAssertEqual(image.width, expectedWidth)
        XCTAssertGreaterThan(image.height, 0)
    }

    /// doNotChange=true の注釈が含まれていてもエラーなくレンダリングされる。
    func testExportRenderer_WithDoNotChangeAnnotation_NoThrow() async throws {
        let url = try makeFixturePNG(width: 800, height: 600)
        let project = sampleProject(imagePath: url.path)
        var config = ExportConfig.default
        config.outputWidth = 1440
        // outputScale defaults to 2.0 → expected pixel width = 1440 * 2 = 2880

        // Should not throw
        let image = try await ExportRenderer().renderImage(project: project, config: config)
        let expectedWidth = Int((Double(config.outputWidth) * config.outputScale).rounded())
        XCTAssertEqual(image.width, expectedWidth)
    }

    // MARK: - Regression: pixelDiff template still works

    func testExportRenderer_PixelDiffTemplate_WidthAndHeight() async throws {
        let beforeURL = try makeFixturePNG(width: 800, height: 600)
        let afterURL  = try makeFixturePNG(width: 800, height: 600)
        var project = ProjectDocument.empty(mode: .beforeAfter)
        project.images = [
            ImageAsset(id: "before", role: .before, path: beforeURL.path,
                       width: 800, height: 600, scale: 1, alignmentOffset: nil),
            ImageAsset(id: "after", role: .after, path: afterURL.path,
                       width: 800, height: 600, scale: 1, alignmentOffset: nil)
        ]
        var config = ExportConfig.default
        config.template = .pixelDiff
        config.outputWidth = 1600

        let image = try await ExportRenderer().renderImage(project: project, config: config)

        XCTAssertEqual(image.width, 1600)
        XCTAssertGreaterThan(image.height, 0)
    }

    // MARK: - Proportional scaling: different widths produce proportionally different heights

    func testSheetRenderer_ProportionalScaling_HeightsDiffer() throws {
        // At a small width (800) and a large width (2400) the heights should scale
        // proportionally, confirming that element sizes respond to outputWidth.
        let url = try makeFixturePNG(width: 800, height: 600)
        let project = sampleProject(imagePath: url.path)

        let imgSource = CGImageSourceCreateWithURL(url as CFURL, nil)!
        let sourceImage = CGImageSourceCreateImageAtIndex(imgSource, 0, nil)!
        let imageSize = CGSize(width: sourceImage.width, height: sourceImage.height)

        var config800 = ExportConfig.default
        config800.outputWidth = 800
        let screenshot800 = SheetRenderer.AnnotatedScreenshot(image: sourceImage, imageSize: imageSize)
        let result800 = SheetRenderer().render(project: project, config: config800, screenshot: screenshot800)

        var config2400 = ExportConfig.default
        config2400.outputWidth = 2400
        let screenshot2400 = SheetRenderer.AnnotatedScreenshot(image: sourceImage, imageSize: imageSize)
        let result2400 = SheetRenderer().render(project: project, config: config2400, screenshot: screenshot2400)

        XCTAssertNotNil(result800)
        XCTAssertNotNil(result2400)
        // pixel width = round(outputWidth * outputScale); both configs use default outputScale=2.0
        let expectedWidth800  = Int((Double(config800.outputWidth)  * config800.outputScale).rounded())
        let expectedWidth2400 = Int((Double(config2400.outputWidth) * config2400.outputScale).rounded())
        XCTAssertEqual(result800?.width,  expectedWidth800,  "pixel width must equal round(outputWidth * outputScale) for 800")
        XCTAssertEqual(result2400?.width, expectedWidth2400, "pixel width must equal round(outputWidth * outputScale) for 2400")
        XCTAssertGreaterThan(result800?.height ?? 0, 0)
        XCTAssertGreaterThan(result2400?.height ?? 0, 0)

        // The 2400-wide sheet should be taller than the 800-wide sheet because all
        // element dimensions (header, footer, badges, text) scale with s = width/1200.
        XCTAssertGreaterThan(
            result2400?.height ?? 0,
            result800?.height ?? 0,
            "larger outputWidth must produce proportionally larger total height"
        )
    }

    // MARK: - outputScale: same outputWidth, scale 1.0 vs 2.0 → pixel width doubles

    func testSheetRenderer_OutputScaleDoublesMakesWidthDouble() throws {
        let url = try makeFixturePNG(width: 800, height: 600)
        let project = sampleProject(imagePath: url.path)

        let imgSource = CGImageSourceCreateWithURL(url as CFURL, nil)!
        let sourceImage = CGImageSourceCreateImageAtIndex(imgSource, 0, nil)!
        let imageSize = CGSize(width: sourceImage.width, height: sourceImage.height)

        var config1x = ExportConfig.default
        config1x.outputWidth = 1000
        config1x.outputScale = 1.0
        let screenshot1x = SheetRenderer.AnnotatedScreenshot(image: sourceImage, imageSize: imageSize)
        let result1x = SheetRenderer().render(project: project, config: config1x, screenshot: screenshot1x)

        var config2x = ExportConfig.default
        config2x.outputWidth = 1000
        config2x.outputScale = 2.0
        let screenshot2x = SheetRenderer.AnnotatedScreenshot(image: sourceImage, imageSize: imageSize)
        let result2x = SheetRenderer().render(project: project, config: config2x, screenshot: screenshot2x)

        XCTAssertNotNil(result1x)
        XCTAssertNotNil(result2x)
        XCTAssertEqual(result1x?.width, 1000, "scale=1.0 → pixel width equals outputWidth")
        XCTAssertEqual(result2x?.width, 2000, "scale=2.0 → pixel width is 2× outputWidth")
        XCTAssertGreaterThan(result1x?.height ?? 0, 0)
        XCTAssertGreaterThan(result2x?.height ?? 0, 0)

        // Aspect ratio preserved: height scales by same factor as width
        let width1x  = Double(result1x!.width)
        let height1x = Double(result1x!.height)
        let width2x  = Double(result2x!.width)
        let height2x = Double(result2x!.height)
        XCTAssertEqual(width2x / width1x, 2.0, accuracy: 0.001, "pixel width doubles with scale 2×")
        XCTAssertEqual(height2x / height1x, 2.0, accuracy: 0.001, "pixel height doubles with scale 2×")
    }

    // MARK: - Regression: exportPackage still writes 3 files + valid annotations.json

    func testExportPackage_WritesThreeFiles_WithDoNotChangeAnnotation() async throws {
        let url = try makeFixturePNG(width: 800, height: 600)
        let project = sampleProject(imagePath: url.path)
        let outDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("sheettest-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: outDir, withIntermediateDirectories: true)

        let result = try await ExportRenderer().exportPackage(
            project: project, config: .default, to: outDir)

        let fm = FileManager.default
        XCTAssertTrue(fm.fileExists(atPath: result.annotatedImagePath.path), "annotated.png missing")
        XCTAssertTrue(fm.fileExists(atPath: result.markdownPath.path), "instructions.md missing")
        XCTAssertTrue(fm.fileExists(atPath: result.annotationsJsonPath.path), "annotations.json missing")

        let data = try Data(contentsOf: result.annotationsJsonPath)
        let json = try JSONSerialization.jsonObject(with: data) as? [String: Any]
        XCTAssertNotNil(json?["annotations"], "annotations.json must contain 'annotations' key")
    }

    // MARK: - M-2: annotated.png の指示順は instructions.md と一致する

    /// 指示カラムの並びが MarkdownRenderer と同じ決定的順序（priority 降順の changes →
    /// doNotChange constraints 末尾）になることを固定する。画像とテキストの読み順同期の回帰テスト。
    func testOrderedInstructionAnnotations_MatchesMarkdownOrder() {
        func annotation(_ id: String, priority: AnnotationPriority, doNotChange: Bool = false) -> Annotation {
            Annotation(
                id: id, type: doNotChange ? .constraint : .spacing, mode: .single,
                targetRect: RectValue(x: 0, y: 0, width: 10, height: 10),
                beforeRect: nil, afterRect: nil, callout: nil,
                instruction: "Instruction \(id).",
                before: nil, after: nil, priority: priority,
                classification: nil, doNotChange: doNotChange, tags: [], status: .confirmed
            )
        }
        // 生成順（＝配列順）: constraint(low) が先頭、changes は priority が混在。
        let confirmed = [
            annotation("A1", priority: .low, doNotChange: true),
            annotation("A2", priority: .low),
            annotation("A3", priority: .high),
            annotation("A4", priority: .medium),
            annotation("A5", priority: .low)
        ]

        let ordered = SheetRenderer.orderedInstructionAnnotations(confirmed)

        // changes: high → medium → low（同 priority は配列順）、constraints は末尾。
        XCTAssertEqual(ordered.map(\.id), ["A3", "A4", "A2", "A5", "A1"])

        // change 部分は MarkdownRenderer の M-2 ソートと完全一致（両出力の読み順同期の根拠）。
        let changes = confirmed.filter { !$0.doNotChange }
        XCTAssertEqual(
            ordered.prefix(changes.count).map(\.id),
            MarkdownRenderer.sortedChangeAnnotations(changes).map(\.id)
        )
    }

    // MARK: - Design Direction band: excludes use display labels

    /// 先頭注釈を削除した後の状態（内部 ID A2, A3 → 表示ラベル A1, A2）で、バンドの Excludes が
    /// instructions.md / annotations.json と同じ表示ラベルになる。内部 ID のまま描くと "A3" となり、
    /// 別の注釈の表示ラベルと一致してしまう。
    func testDirectiveBandExcludesUseDisplayLabels() {
        var project = sampleProject(imagePath: "/dev/null/unused.png")
        project.annotations[0].id = "A2"
        project.annotations[1].id = "A3"
        let directive = ProjectDirective(id: "D1", type: .modernize, excludes: ["A3", "A9"])
        project.directives = [directive]

        let lines = SheetRenderer().directiveBandLines(directive, project: project)

        XCTAssertTrue(lines.body.contains("Excludes: A2, A9 (removed)"),
                      "excludes must be rendered as display labels; got \(lines.body)")
    }

    // MARK: - Variants instruction overrides

    /// annotated.png の Change Instructions カードも版別の指示文を載せ、その分だけカードを伸ばす
    /// （docs/spec/16 Change List。載せないと instructions.md が上書きした共通文だけが画像に残る）。
    func testVariantInstructionOverridesExtendInstructionsCard() {
        var change = Annotation(id: "A1", type: .layout, mode: .variants,
                                targetRect: nil, beforeRect: nil, afterRect: nil, callout: nil,
                                instruction: "Make the CTA full-width.", before: nil, after: nil,
                                priority: .high, classification: nil, doNotChange: false,
                                tags: [], status: .confirmed)
        change.variantRects = [VariantRect(variantKey: "web", rect: RectValue(x: 10, y: 10, width: 100, height: 30))]
        let renderer = SheetRenderer()
        func cardHeight() -> CGFloat {
            renderer.estimateInstructionsHeight(confirmed: [change], columnWidth: 480, includeAppliesTo: true,
                                                variantLabels: ["web": "Web"], s: 1)
        }
        let commonOnly = cardHeight()

        change.variantInstructions = [VariantInstruction(variantKey: "web", instruction: "Stay within the 720px form column.")]

        XCTAssertGreaterThan(cardHeight(), commonOnly)
    }

    /// カードの版ラベルは project の版から引く。読み込めないパネル画像があっても、
    /// 描画と高さ見積もりが instructions.md と同じラベル（"App"）を使うようにする。
    func testInstructionsVariantLabelMapUsesProjectVariantsEvenWhenImagesAreMissing() {
        var project = ProjectDocument.empty(mode: .variants)
        project.images = [
            ImageAsset(id: "web", role: .source, path: "/dev/null/web.png", width: 1440, height: 900, scale: 2,
                       alignmentOffset: nil, variant: VariantRef(key: "web", label: "Web")),
            ImageAsset(id: "app", role: .source, path: "/dev/null/app.png", width: 390, height: 844, scale: 3,
                       alignmentOffset: nil, variant: VariantRef(key: "app", label: "App"))
        ]

        XCTAssertEqual(SheetRenderer.instructionsVariantLabelMap(for: project), ["web": "Web", "app": "App"])

        project.mode = .single
        XCTAssertNil(SheetRenderer.instructionsVariantLabelMap(for: project))
    }
}
