import XCTest
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers
@testable import PatchLens

/// Conformance Pass の export ゲート（フェーズ6）。
/// フラグ ON かつ verdict ありで conformance.md を出力し、OFF では既存 3 ファイルのみ。
final class ConformanceExportTests: XCTestCase {

    private func makeImageFile(name: String) throws -> URL {
        let w = 200, h = 150, bpp = 4, bytesPerRow = 200 * 4
        var buf = [UInt8](repeating: 0, count: h * bytesPerRow)
        for i in stride(from: 0, to: buf.count, by: bpp) {
            buf[i] = 51; buf[i + 1] = 102; buf[i + 2] = 204; buf[i + 3] = 255
        }
        let cs = CGColorSpace(name: CGColorSpace.sRGB)!
        let image = buf.withUnsafeMutableBytes { ptr -> CGImage in
            CGContext(data: ptr.baseAddress, width: w, height: h, bitsPerComponent: 8,
                      bytesPerRow: bytesPerRow, space: cs,
                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!.makeImage()!
        }
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("\(name)-\(UUID().uuidString).png")
        let dest = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil)!
        CGImageDestinationAddImage(dest, image, nil)
        guard CGImageDestinationFinalize(dest) else { throw NSError(domain: "png", code: 1) }
        return url
    }

    private func projectWithVerdicts() throws -> ProjectDocument {
        let sourceURL = try makeImageFile(name: "source")
        var project = ProjectDocument.empty(mode: .single)
        project.images = [ImageAsset(id: "source", role: .source, path: sourceURL.path,
                                     width: 200, height: 150, scale: 1, alignmentOffset: nil)]
        project.verdicts = [
            ConformanceVerdict(annotationID: "A1", verdict: .satisfied,
                               changedPixelRatio: 0.4, source: .auto),
            ConformanceVerdict(annotationID: "A2", verdict: .unclear,
                               changedPixelRatio: 0.05, source: .human)
        ]
        return project
    }

    private func flags(on: Bool) -> FeatureFlags {
        let suite = UserDefaults(suiteName: "conformance-export-\(UUID().uuidString)")!
        suite.set(on, forKey: FeatureFlags.Key.conformancePass)
        return FeatureFlags(defaults: suite)
    }

    private func tempExportDir() -> URL {
        FileManager.default.temporaryDirectory
            .appendingPathComponent("export-\(UUID().uuidString)", isDirectory: true)
    }

    // MARK: - Flag ON: conformance.md written

    func testFlagOn_WithVerdicts_WritesConformanceMarkdown() async throws {
        let project = try projectWithVerdicts()
        let dir = tempExportDir()
        let renderer = ExportRenderer(featureFlags: flags(on: true))

        let result = try await renderer.exportPackage(project: project, config: project.exportConfig, to: dir)

        let conformanceURL = dir.appendingPathComponent("conformance.md")
        XCTAssertNotNil(result.conformanceMarkdownPath)
        XCTAssertTrue(FileManager.default.fileExists(atPath: conformanceURL.path),
                      "conformance.md must exist when flag ON and verdicts present")
        let body = try String(contentsOf: conformanceURL, encoding: .utf8)
        XCTAssertTrue(body.contains("A1"))
        XCTAssertTrue(body.contains("satisfied"))
        XCTAssertTrue(body.contains("human"))
        // README の読み順も manifest.json の readOrder と同じく conformance.md で終わる。
        let readme = try String(contentsOf: result.readmePath, encoding: .utf8)
        XCTAssertTrue(readme.contains("5. `conformance.md`"), readme)
    }

    // MARK: - Flag OFF: conformance.md absent, existing output untouched

    func testFlagOff_NoConformanceMarkdown_ExistingOutputUntouched() async throws {
        let project = try projectWithVerdicts()
        let dir = tempExportDir()
        let renderer = ExportRenderer(featureFlags: flags(on: false))

        let result = try await renderer.exportPackage(project: project, config: project.exportConfig, to: dir)

        XCTAssertNil(result.conformanceMarkdownPath)
        XCTAssertFalse(FileManager.default.fileExists(atPath: dir.appendingPathComponent("conformance.md").path),
                       "conformance.md must NOT exist when flag OFF")
        let readme = try String(contentsOf: result.readmePath, encoding: .utf8)
        XCTAssertFalse(readme.contains("conformance.md"), "書き出していないファイルを読み順に載せない")
        // 既存の 3 ファイルは常に出力される。
        XCTAssertTrue(FileManager.default.fileExists(atPath: result.annotatedImagePath.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: result.markdownPath.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: result.annotationsJsonPath.path))
    }

    // MARK: - Flag ON but no verdicts: still skipped

    func testFlagOn_NoVerdicts_SkipsConformanceMarkdown() async throws {
        var project = try projectWithVerdicts()
        project.verdicts = []
        let dir = tempExportDir()
        let renderer = ExportRenderer(featureFlags: flags(on: true))

        let result = try await renderer.exportPackage(project: project, config: project.exportConfig, to: dir)

        XCTAssertNil(result.conformanceMarkdownPath,
                     "no verdicts means no conformance.md even with flag ON")
        XCTAssertFalse(FileManager.default.fileExists(atPath: dir.appendingPathComponent("conformance.md").path))
    }

    // MARK: - FeatureFlags default ON with kill-switch

    func testFeatureFlag_DefaultsOn() {
        let suite = UserDefaults(suiteName: "default-on-\(UUID().uuidString)")!
        XCTAssertTrue(FeatureFlags(defaults: suite).conformancePass,
                      "conformancePass must default to true when unset (rollout complete)")
    }

    func testFeatureFlag_ExplicitFalse_ActsAsKillSwitch() {
        let suite = UserDefaults(suiteName: "kill-switch-\(UUID().uuidString)")!
        suite.set(false, forKey: FeatureFlags.Key.conformancePass)
        XCTAssertFalse(FeatureFlags(defaults: suite).conformancePass,
                       "an explicitly-set false must still disable Conformance Pass")
    }

    func testFeatureFlag_ExplicitTrue_StaysOn() {
        // Mirrors the false case for completeness: an explicit true must not accidentally
        // round-trip through the non-Bool branch.
        let suite = UserDefaults(suiteName: "explicit-true-\(UUID().uuidString)")!
        suite.set(true, forKey: FeatureFlags.Key.conformancePass)
        XCTAssertTrue(FeatureFlags(defaults: suite).conformancePass)
    }

    func testFeatureFlag_NonBoolValueStored_CastFailureFallsBackToOn() {
        // `object(forKey:)` returns non-nil for the stored String, so the guard's nil-check does
        // NOT trigger the "unset" branch. The `as? Bool` cast then fails, and the flag must fall
        // back to the default-ON value (true) rather than crash or silently coerce to the
        // kill-switch (false). This documents that a corrupted/foreign-written defaults value
        // does not accidentally arm the kill-switch.
        let suite = UserDefaults(suiteName: "non-bool-\(UUID().uuidString)")!
        suite.set("not-a-bool", forKey: FeatureFlags.Key.conformancePass)
        XCTAssertTrue(FeatureFlags(defaults: suite).conformancePass,
                      "a non-Bool stored value must not be mistaken for the false kill-switch")
    }

    func testFeatureFlag_IntegerZeroStored_BridgesToFalseKillSwitch() {
        // Foundation quirk (not a FeatureFlags bug): NSNumber(0) bridges successfully to
        // `as? Bool` as `false`, unlike a genuinely non-Bool type (String, below). So an integer
        // 0 written under this key — e.g. by a script or an older writer that used an Int instead
        // of a Bool literal — silently engages the kill-switch exactly as an explicit `false`
        // would, rather than falling through to the "non-Bool, default true" branch.
        let suite = UserDefaults(suiteName: "int-zero-\(UUID().uuidString)")!
        suite.set(0, forKey: FeatureFlags.Key.conformancePass)
        XCTAssertFalse(FeatureFlags(defaults: suite).conformancePass,
                       "NSNumber(0) bridges to Bool(false) via 'as? Bool', so it reads as the kill-switch")
    }

    func testFeatureFlag_IntegerOneStored_BridgesToTrueOn() {
        // Mirrors the zero case: NSNumber(1) bridges to Bool(true), landing on the same
        // default-on outcome as "unset" would, just via the successful-cast branch instead of
        // the nil-guard branch.
        let suite = UserDefaults(suiteName: "int-one-\(UUID().uuidString)")!
        suite.set(1, forKey: FeatureFlags.Key.conformancePass)
        XCTAssertTrue(FeatureFlags(defaults: suite).conformancePass)
    }

    func testFeatureFlag_ArrayValueStored_TrulyNonBridgeable_FallsBackToOn() {
        // An Array is a value type Foundation's NSNumber bridging can never coerce to Bool
        // (unlike Int/Double), so this exercises the actual `as? Bool` failure path distinctly
        // from the Int-bridging quirk above.
        let suite = UserDefaults(suiteName: "non-bool-array-\(UUID().uuidString)")!
        suite.set(["unexpected"], forKey: FeatureFlags.Key.conformancePass)
        XCTAssertTrue(FeatureFlags(defaults: suite).conformancePass,
                      "a value type that cannot bridge to Bool at all must fall back to default-on")
    }
}
