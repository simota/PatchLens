import AppKit
import Foundation

/// XCUITest から実 UI の主要導線を安定して検証するための起動契約。
/// `--patchlens-ui-test` が無い通常起動では一切有効にならない。
enum UITestSupport {
    static let enabledArgument = "--patchlens-ui-test"
    static let runIDArgument = "--patchlens-ui-test-run-id"

    static var isEnabled: Bool {
        #if DEBUG
        ProcessInfo.processInfo.arguments.contains(enabledArgument) && runID != nil
        #else
        false
        #endif
    }

    static var runID: String? {
        #if DEBUG
        guard let rawValue = value(after: runIDArgument),
              rawValue.count == 36,
              let uuid = UUID(uuidString: rawValue),
              uuid.uuidString == rawValue.uppercased()
        else { return nil }
        return uuid.uuidString
        #else
        nil
        #endif
    }

    static var rootDirectory: URL? {
        guard isEnabled, let runID else { return nil }
        return FileManager.default.temporaryDirectory
            .appendingPathComponent("PatchLensUITests", isDirectory: true)
            .appendingPathComponent(runID, isDirectory: true)
    }

    static var projectURL: URL? {
        rootDirectory?.appendingPathComponent("MVP.patchlens", isDirectory: true)
    }

    static var exportDirectory: URL? {
        rootDirectory?.appendingPathComponent("Exports", isDirectory: true)
    }

    @MainActor
    static func prepare(viewModel: ProjectViewModel) throws {
        #if DEBUG
        guard isEnabled, let rootDirectory, let projectURL else { return }

        try FileManager.default.createDirectory(at: rootDirectory, withIntermediateDirectories: true)
        if !FileManager.default.fileExists(atPath: projectURL.path) {
            let imageURL = rootDirectory.appendingPathComponent("fixture.png")
            try writeFixtureImage(to: imageURL)

            var project = ProjectDocument.empty(mode: .single)
            project.title = "MVP UI Test"
            project.goal = "Verify the primary PatchLens editing journey."
            project.screenName = "Synthetic fixture"
            project.images = [
                ImageAsset(
                    id: "fixture-source",
                    role: .source,
                    path: imageURL.path,
                    width: 640,
                    height: 480,
                    scale: 1,
                    alignmentOffset: nil,
                    variant: nil
                )
            ]
            project.annotations = [
                Annotation(
                    id: "A1",
                    type: .resize,
                    mode: .single,
                    targetRect: RectValue(x: 120, y: 100, width: 220, height: 140),
                    beforeRect: nil,
                    afterRect: nil,
                    callout: nil,
                    instruction: "Initial fixture instruction",
                    before: nil,
                    after: nil,
                    priority: .high,
                    classification: nil,
                    doNotChange: false,
                    tags: ["ui-test"],
                    status: .confirmed
                )
            ]
            project.annotationSeq = 1
            // Readiness gate の Small Text 基準（最小14px）を満たす実用的なfixtureにする。
            project.exportConfig.outputWidth = 1200
            project.exportConfig.outputScale = 1
            project.exportConfig.includeSourceImages = false
            project.exportConfig.includeZoomedDetails = false
            project.exportConfig.includeHumanReadable = false
            _ = try ProjectStore().save(project, to: projectURL)
        }

        try viewModel.openProject(at: projectURL)
        viewModel.selectedAnnotationID = "A1"
        viewModel.selectTool(.select)
        #endif
    }

    private static func value(after argument: String) -> String? {
        let arguments = ProcessInfo.processInfo.arguments
        guard let index = arguments.firstIndex(of: argument), arguments.indices.contains(index + 1) else {
            return nil
        }
        return arguments[index + 1]
    }

    @MainActor
    private static func writeFixtureImage(to url: URL) throws {
        #if DEBUG
        guard let bitmap = NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: 640,
            pixelsHigh: 480,
            bitsPerSample: 8,
            samplesPerPixel: 4,
            hasAlpha: true,
            isPlanar: false,
            colorSpaceName: .deviceRGB,
            bytesPerRow: 0,
            bitsPerPixel: 0
        ) else {
            throw PatchLensError.imageLoadFailed
        }

        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: bitmap)
        NSColor(calibratedRed: 0.95, green: 0.97, blue: 1.0, alpha: 1).setFill()
        NSRect(x: 0, y: 0, width: 640, height: 480).fill()
        NSColor(calibratedRed: 0.12, green: 0.35, blue: 0.78, alpha: 1).setFill()
        NSBezierPath(roundedRect: NSRect(x: 120, y: 240, width: 220, height: 140), xRadius: 18, yRadius: 18).fill()
        NSGraphicsContext.restoreGraphicsState()

        guard let data = bitmap.representation(using: .png, properties: [:]) else {
            throw PatchLensError.imageLoadFailed
        }
        try data.write(to: url, options: .atomic)
        #endif
    }
}
