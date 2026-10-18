import XCTest
import CoreGraphics
@testable import PatchLens

/// docs/spec/09 §LLM Readability Diagnostics の Small Text / Overlapping Callouts をロックダウンする。
/// どちらも config（outputWidth/outputScale）依存のため `run(on:config:)` 経由でのみ発火する。
final class ReadabilityDiagnosticsTextLayoutTests: XCTestCase {

    // MARK: - Helpers

    private func makeAnnotation(
        id: String,
        rect: RectValue?,
        destinationRect: RectValue? = nil,
        type: AnnotationType = .copy
    ) -> Annotation {
        Annotation(
            id: id, type: type, mode: .single,
            targetRect: rect, beforeRect: nil, afterRect: nil, callout: nil,
            instruction: "Change this", before: nil, after: nil, priority: .medium,
            classification: nil, doNotChange: false, tags: [], status: .confirmed,
            destinationRect: destinationRect
        )
    }

    private func makeProject(annotations: [Annotation], sourceWidth: Int = 1000, sourceHeight: Int = 1000) -> ProjectDocument {
        var project = ProjectDocument.empty()
        project.title = "Text layout"
        project.images = [
            ImageAsset(id: "src", role: .source, path: "/dev/null/src.png",
                       width: sourceWidth, height: sourceHeight, scale: 1, alignmentOffset: nil)
        ]
        project.annotations = annotations
        return project
    }

    private func codes(_ diagnostics: [ReadabilityDiagnostics.Diagnostic]) -> [String] {
        diagnostics.map { $0.code }
    }

    private func highQualityConfig(includeZoomedDetails: Bool = false) -> ExportConfig {
        ExportConfig(
            template: .codingAgentPatch, quality: .high, outputWidth: 2600, outputScale: 2,
            includeSourceImages: false, includeZoomedDetails: includeZoomedDetails,
            showLegend: true, includeHumanReadable: false
        )
    }

    /// シート高さの計算を複写せず、実際の bitmap 幅から device 倍率を逆算して診断と照合する。
    @discardableResult
    private func assertTextSizeMatchesRender(
        project: ProjectDocument,
        config: ExportConfig,
        screenshot: SheetRenderer.AnnotatedScreenshot,
        expectsSmallText: Bool = true,
        file: StaticString = #filePath,
        line: UInt = #line
    ) throws -> CGFloat {
        let rendered = try XCTUnwrap(
            SheetRenderer().render(project: project, config: config, screenshot: screenshot),
            file: file, line: line
        )
        let logicalWidth = CGFloat(config.outputWidth)
        let s = logicalWidth / 1200
        let actualDevice = CGFloat(rendered.width) / logicalWidth
        let actualBodyTextPx = 17 * s * actualDevice
        let measured = SheetRenderer.smallestRenderedTextPx(project: project, config: config)
        // bitmap 幅の整数丸めによる差は本文フォントで約 0.0071px 以下。
        XCTAssertEqual(measured, actualBodyTextPx, accuracy: 0.02, file: file, line: line)
        XCTAssertEqual(
            codes(ReadabilityDiagnostics().run(on: project, config: config)).contains("small-text"),
            expectsSmallText, file: file, line: line
        )
        if expectsSmallText {
            XCTAssertLessThan(measured, 14, file: file, line: line)
            XCTAssertEqual(rendered.height, SheetRenderer.maximumOutputDimension, file: file, line: line)
        } else {
            XCTAssertGreaterThanOrEqual(measured, 14, file: file, line: line)
        }
        return measured
    }

    private func makeImage(width: Int, height: Int) throws -> CGImage {
        let context = try XCTUnwrap(CGContext(
            data: nil, width: width, height: height,
            bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        context.setFillColor(CGColor(gray: 0.8, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: CGFloat(width), height: CGFloat(height)))
        return try XCTUnwrap(context.makeImage())
    }

    // MARK: - small-text (warning)

    func testSmallText_FiresWhenOutputWidthIsTiny() {
        let project = makeProject(annotations: [makeAnnotation(id: "A1", rect: RectValue(x: 10, y: 10, width: 40, height: 40))])
        let config = ExportConfig(
            template: .codingAgentPatch, quality: .standard, outputWidth: 200, outputScale: 1.0,
            includeSourceImages: false, includeZoomedDetails: false, showLegend: true, includeHumanReadable: false
        )
        let diagnostics = ReadabilityDiagnostics().run(on: project, config: config)
        XCTAssertTrue(codes(diagnostics).contains("small-text"), "outputWidth=200 では文字が 14px を切るはず")
    }

    func testSmallText_DoesNotFireAtDefaultQuality() {
        let project = makeProject(annotations: [makeAnnotation(id: "A1", rect: RectValue(x: 10, y: 10, width: 40, height: 40))])
        let diagnostics = ReadabilityDiagnostics().run(on: project, config: .default)
        XCTAssertFalse(codes(diagnostics).contains("small-text"), "既定の high quality (2600x2.0) では文字は十分大きい")
    }

    func testSmallText_DoesNotFireWithNoConfirmedAnnotations() {
        let project = makeProject(annotations: [])
        let config = ExportConfig(
            template: .codingAgentPatch, quality: .standard, outputWidth: 200, outputScale: 1.0,
            includeSourceImages: false, includeZoomedDetails: false, showLegend: true, includeHumanReadable: false
        )
        let diagnostics = ReadabilityDiagnostics().run(on: project, config: config)
        XCTAssertFalse(codes(diagnostics).contains("small-text"), "確定注釈が無ければ Small Text は評価対象がない")
    }

    func testSmallText_TallImageCapMatchesActualRenderedTextSize() throws {
        let project = makeProject(
            annotations: [makeAnnotation(id: "A1", rect: RectValue(x: 10, y: 10, width: 40, height: 40))],
            sourceWidth: 1000, sourceHeight: 20000
        )
        try assertTextSizeMatchesRender(
            project: project, config: highQualityConfig(),
            screenshot: SheetRenderer.AnnotatedScreenshot(image: nil, imageSize: CGSize(width: 1000, height: 20000))
        )
    }

    func testSmallText_InstructionColumnHeightCanTriggerCapWithoutATallImage() throws {
        let annotations: [Annotation] = (1...120).map { (index: Int) -> Annotation in
            let column = (index - 1) % 12
            let row = (index - 1) / 12
            let rect = RectValue(x: CGFloat(column * 80), y: CGFloat(row * 90), width: 40, height: 40)
            return makeAnnotation(id: "A\(index)", rect: rect)
        }
        let project = makeProject(annotations: annotations)
        let config = highQualityConfig()
        let oneInstruction = makeProject(annotations: Array(annotations.prefix(1)))
        XCTAssertFalse(codes(ReadabilityDiagnostics().run(on: oneInstruction, config: config)).contains("small-text"))

        try assertTextSizeMatchesRender(
            project: project, config: config,
            screenshot: SheetRenderer.AnnotatedScreenshot(image: nil, imageSize: CGSize(width: 1000, height: 1000))
        )
    }

    func testSmallText_ZoomDetailsHeightIsIncludedOnlyWhenEnabled() throws {
        let image = try makeImage(width: 16, height: 16)
        let crop = RectValue(x: 2, y: 2, width: 8, height: 8)
        var project = makeProject(
            annotations: [makeAnnotation(id: "A1", rect: crop)], sourceWidth: 16, sourceHeight: 16
        )
        project.zoomInsets = (1...120).map {
            ZoomInset(id: "Z\($0)", annotationId: "A1", title: "Detail", beforeCropRect: nil,
                      afterCropRect: crop, magnification: 2, caption: nil)
        }
        let screenshot = SheetRenderer.AnnotatedScreenshot(image: image, imageSize: CGSize(width: 16, height: 16))
        let withoutDetails = try assertTextSizeMatchesRender(
            project: project, config: highQualityConfig(), screenshot: screenshot, expectsSmallText: false
        )
        let withDetails = try assertTextSizeMatchesRender(
            project: project, config: highQualityConfig(includeZoomedDetails: true), screenshot: screenshot
        )
        XCTAssertLessThan(withDetails, withoutDetails, "Zoom Details の高さによる縮小を診断へ反映する")
    }

    func testSmallText_ComparisonModesUseTallestPanelMetadata() throws {
        let squareImage = try makeImage(width: 8, height: 8)
        let tallImage = try makeImage(width: 8, height: 320)
        let squareSize = CGSize(width: 1000, height: 1000)
        let tallSize = CGSize(width: 1000, height: 40000)
        let rect = RectValue(x: 0, y: 0, width: 1, height: 1)

        for mode in [ProjectMode.beforeAfter, .variants] {
            var project = ProjectDocument.empty(mode: mode)
            project.title = "Tall comparison"
            project.images = [
                ImageAsset(id: "first", role: mode == .beforeAfter ? .before : .source,
                           path: "/dev/null/first.png", width: 1000, height: 1000, scale: 1, alignmentOffset: nil,
                           variant: mode == .variants ? VariantRef(key: "first", label: "First") : nil),
                ImageAsset(id: "second", role: mode == .beforeAfter ? .after : .source,
                           path: "/dev/null/second.png", width: 1000, height: 40000, scale: 1, alignmentOffset: nil,
                           variant: mode == .variants ? VariantRef(key: "second", label: "Second") : nil)
            ]
            var annotation = makeAnnotation(id: "A1", rect: nil)
            annotation.mode = mode
            let screenshot: SheetRenderer.AnnotatedScreenshot
            if mode == .beforeAfter {
                annotation.beforeRect = rect
                annotation.afterRect = rect
                screenshot = SheetRenderer.AnnotatedScreenshot(
                    image: nil, imageSize: .zero,
                    beforeImage: squareImage, beforeImageSize: squareSize,
                    afterImage: tallImage, afterImageSize: tallSize
                )
            } else {
                annotation.variantRects = [
                    VariantRect(variantKey: "first", rect: rect, callout: nil),
                    VariantRect(variantKey: "second", rect: rect, callout: nil)
                ]
                screenshot = SheetRenderer.AnnotatedScreenshot(
                    image: nil, imageSize: .zero,
                    variantImages: [(asset: project.images[0], image: squareImage),
                                    (asset: project.images[1], image: tallImage)]
                )
            }
            project.annotations = [annotation]
            try assertTextSizeMatchesRender(project: project, config: highQualityConfig(), screenshot: screenshot)
        }
    }

    // MARK: - overlapping-callouts (warning)

    func testOverlappingCallouts_FiresWhenBadgesShareTheSameAnchor() {
        let project = makeProject(annotations: [
            makeAnnotation(id: "A1", rect: RectValue(x: 0, y: 0, width: 50, height: 50)),
            makeAnnotation(id: "A2", rect: RectValue(x: 0, y: 0, width: 50, height: 50))
        ])
        let diagnostics = ReadabilityDiagnostics().run(on: project, config: .default)
        XCTAssertTrue(codes(diagnostics).contains("overlapping-callouts"), "同一原点の 2 バッジは衝突回避で避退させられるはず")
    }

    func testOverlappingCallouts_DoesNotFireWhenTargetsAreFarApart() {
        let project = makeProject(annotations: [
            makeAnnotation(id: "A1", rect: RectValue(x: 0, y: 0, width: 50, height: 50)),
            makeAnnotation(id: "A2", rect: RectValue(x: 900, y: 900, width: 50, height: 50))
        ])
        let diagnostics = ReadabilityDiagnostics().run(on: project, config: .default)
        XCTAssertFalse(codes(diagnostics).contains("overlapping-callouts"), "離れた領域のバッジは重ならないはず")
    }

    func testOverlappingCallouts_DoesNotFireWithSingleAnnotation() {
        let project = makeProject(annotations: [makeAnnotation(id: "A1", rect: RectValue(x: 0, y: 0, width: 50, height: 50))])
        let diagnostics = ReadabilityDiagnostics().run(on: project, config: .default)
        XCTAssertFalse(codes(diagnostics).contains("overlapping-callouts"), "バッジが 1 個なら衝突しようがない")
    }

    // MARK: - includeHumanReadable=false でも常に評価される

    func testTextLayoutDiagnostics_EvaluatedEvenWhenHumanReadableIsOff() {
        let project = makeProject(annotations: [
            makeAnnotation(id: "A1", rect: RectValue(x: 0, y: 0, width: 50, height: 50)),
            makeAnnotation(id: "A2", rect: RectValue(x: 0, y: 0, width: 50, height: 50))
        ])
        var config = ExportConfig.default
        config.includeHumanReadable = false
        let diagnostics = ReadabilityDiagnostics().run(on: project, config: config)
        XCTAssertTrue(codes(diagnostics).contains("overlapping-callouts"),
                       "テキストレイアウト診断は human-readable 専用ではないので OFF でも発火する")
    }
}
