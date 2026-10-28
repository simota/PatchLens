import XCTest
import CoreGraphics
import CoreText
import ImageIO
import UniformTypeIdentifiers
@testable import PatchLens

/// 開いて目視確認できる `.patchlens` サンプルパッケージを、アプリの実 Codable / ProjectStore を
/// 通して生成するジェネレータ（docs/spec/07, 10, 16, 17, 18）。
///
/// 通常の `make test` では走らせない。環境変数 `PATCHLENS_SAMPLE_OUT` が設定されているときのみ
/// 実行し、その値を出力ディレクトリとして 3 パッケージを書き出す。手書き JSON ではなく実モデルを
/// 経由するため、型・必須フィールド・自己完結性（images 同梱・相対パス化）が保証される。
///
/// 再生成: `make samples`（= `PATCHLENS_SAMPLE_OUT=$(CURDIR)/samples` を設定して本テストのみ実行）。
final class SampleProjectGeneratorTests: XCTestCase {

    // MARK: - Skip gate

    /// パッケージの書き出し先（サンドボックス内ステージング）を返す。
    ///
    /// 環境変数 `PATCHLENS_SAMPLE_OUT` が未設定なら早期 skip し、通常の `make test` を汚さない。
    ///
    /// App Sandbox（`files.user-selected.read-write` のみ許可）下では、テストホストは任意パス
    /// （リポジトリの `samples/`）へ直接書けない。そこでアプリのサンドボックスコンテナ内 Caches に
    /// 安定したサブディレクトリ（`patchlens-samples/`）を用意してそこへ書き出し、最終配置先 `samples/`
    /// へのコピーはサンドボックス外で動く Makefile（`make samples`）に委ねる。
    /// 戻り値はそのステージングディレクトリ。`PATCHLENS_SAMPLE_OUT` 自体はゲート兼ログ用途。
    private func sampleOutputDirectory() throws -> URL {
        guard let raw = ProcessInfo.processInfo.environment["PATCHLENS_SAMPLE_OUT"],
              !raw.trimmingCharacters(in: .whitespaces).isEmpty else {
            throw XCTSkip("Set PATCHLENS_SAMPLE_OUT to generate sample .patchlens packages (e.g. `make samples`).")
        }
        let caches = try FileManager.default.url(
            for: .cachesDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
        let staging = caches.appendingPathComponent("patchlens-samples", isDirectory: true)
        try FileManager.default.createDirectory(at: staging, withIntermediateDirectories: true)
        // ステージングの絶対パスを stdout に出す（Makefile はこの定位置からコピーする）。
        print("PATCHLENS_SAMPLE_STAGING=\(staging.path)")
        return staging
    }

    /// 合成 PNG の一時置き場（パッケージ取り込み前のソース）。
    private func scratchDirectory() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("patchlens-sample-src")
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    // MARK: - Tests (one package each)

    func testGenerateAllAnnotationsSinglePackage() throws {
        let out = try sampleOutputDirectory()
        let scratch = try scratchDirectory()

        let (project, expectedTypes) = try makeAllAnnotationsSingleProject(scratch: scratch)
        let pkg = out.appendingPathComponent("AllAnnotations-Single.patchlens", isDirectory: true)

        let loaded = try saveAndReload(project, to: pkg)

        // ラウンドトリップで件数が一致する（生成物が壊れていない自己検証）。
        XCTAssertEqual(loaded.mode, .single)
        XCTAssertEqual(loaded.annotations.count, project.annotations.count)
        XCTAssertEqual(loaded.zoomInsets.count, project.zoomInsets.count)
        XCTAssertEqual(loaded.redactions.count, project.redactions.count)
        XCTAssertEqual(loaded.directives.count, project.directives.count)
        XCTAssertEqual(loaded.relations.count, project.relations.count)

        // AnnotationType の全 case が最低 1 件含まれる。
        let presentTypes = Set(loaded.annotations.map { $0.type })
        for type in AnnotationType.allCases {
            XCTAssertTrue(presentTypes.contains(type),
                          "AllAnnotations-Single must include AnnotationType.\(type.rawValue)")
        }
        XCTAssertEqual(presentTypes, expectedTypes)

        // status 三種を確認できる（confirmed/candidate/ignored が各 1 件以上）。
        let statuses = Set(loaded.annotations.map { $0.status })
        XCTAssertTrue(statuses.contains(.confirmed))
        XCTAssertTrue(statuses.contains(.candidate))
        XCTAssertTrue(statuses.contains(.ignored))
        XCTAssertTrue(loaded.annotations.filter { $0.status == .ignored }.allSatisfy {
            !($0.exclusionReason?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true)
        }, "Ignored sample annotations need a reason so the sample can pass the export readiness gate")

        // priority が分散している。
        let priorities = Set(loaded.annotations.map { $0.priority })
        XCTAssertEqual(priorities, Set(AnnotationPriority.allCases))

        // constraint(doNotChange) が constraintReason 付きで存在する。
        XCTAssertTrue(loaded.annotations.contains { $0.doNotChange && $0.constraintReason != nil })

        // 単一 instruction に日本語・英語が混在している（人間用確認のため）。
        XCTAssertTrue(loaded.annotations.contains {
            HumanReadableLocalizer.containsJapaneseChars($0.instruction)
        })
        XCTAssertTrue(loaded.annotations.contains {
            !HumanReadableLocalizer.containsJapaneseChars($0.instruction)
        })

        // 画像が同梱され相対パスで解決されている（自己完結）。
        try assertSelfContained(loaded, packageURL: pkg)
    }

    func testGenerateBeforeAfterPackage() throws {
        let out = try sampleOutputDirectory()
        let scratch = try scratchDirectory()

        let project = try makeBeforeAfterProject(scratch: scratch)
        let pkg = out.appendingPathComponent("BeforeAfter.patchlens", isDirectory: true)

        let loaded = try saveAndReload(project, to: pkg)

        XCTAssertEqual(loaded.mode, .beforeAfter)
        XCTAssertEqual(loaded.images.count, 2)
        XCTAssertEqual(loaded.annotations.count, project.annotations.count)
        XCTAssertEqual(loaded.diffGroups.count, project.diffGroups.count)

        // before/after rect を持つ注釈がある。
        XCTAssertTrue(loaded.annotations.contains { $0.beforeRect != nil && $0.afterRect != nil })
        // constraint が 1 件以上。
        XCTAssertTrue(loaded.annotations.contains { $0.doNotChange })

        // DiffGroup の classification が複数種そろっている。
        let classifications = Set(loaded.diffGroups.map { $0.classification })
        XCTAssertEqual(classifications, Set(["added", "removed", "changed", "unknown"]))

        try assertSelfContained(loaded, packageURL: pkg)
    }

    func testGenerateVariantsPackage() throws {
        let out = try sampleOutputDirectory()
        let scratch = try scratchDirectory()

        let project = try makeVariantsProject(scratch: scratch)
        let pkg = out.appendingPathComponent("Variants.patchlens", isDirectory: true)

        let loaded = try saveAndReload(project, to: pkg)

        XCTAssertEqual(loaded.mode, .variants)
        XCTAssertEqual(loaded.images.count, project.images.count)
        XCTAssertTrue(loaded.images.allSatisfy { $0.variant != nil })

        // variantRects を持つ注釈がある。
        XCTAssertTrue(loaded.annotations.contains { ($0.variantRects?.count ?? 0) >= 2 })
        // variantInstructions を持つ注釈がある。
        XCTAssertTrue(loaded.annotations.contains { ($0.variantInstructions?.isEmpty == false) })

        // Correspondence の parity が複数種そろっている。
        let parities = Set(loaded.correspondences.map { $0.parity })
        XCTAssertEqual(parities, Set(ParityKind.allCases))

        XCTAssertEqual(loaded.redactions.count, 1)
        try assertSelfContained(loaded, packageURL: pkg)
    }

    /// 初回起動の空状態から開く同梱見本（アプリの Resources に入る）と、サイトに載せる実エクスポート。
    /// 変更 2 件 + Do Not Change 1 件だけの最小の実装契約。書き出しゲートを通ることもここで保証する。
    @MainActor
    func testGenerateFirstContractPackageAndExport() async throws {
        let out = try sampleOutputDirectory()
        let scratch = try scratchDirectory()

        let project = try makeFirstContractProject(scratch: scratch)
        let pkg = out.appendingPathComponent("FirstContract.patchlens", isDirectory: true)
        let loaded = try saveAndReload(project, to: pkg)
        try assertSelfContained(loaded, packageURL: pkg)
        XCTAssertEqual(loaded.annotations.map(\.id), ["A1", "A2", "A3"])
        XCTAssertEqual(loaded.annotations.filter(\.doNotChange).map(\.id), ["A3"])

        let viewModel = ProjectViewModel()
        viewModel.project = loaded
        let warnings = ReadabilityDiagnostics().run(on: loaded, config: loaded.exportConfig)
            .filter { $0.severity != .info }.map(\.message)
        XCTAssertEqual(warnings, [], "The bundled sample must be exportable as-is")
        XCTAssertTrue(viewModel.exportReadiness.canExport)

        let exportDir = out.appendingPathComponent("FirstContract-export", isDirectory: true)
        if FileManager.default.fileExists(atPath: exportDir.path) {
            try FileManager.default.removeItem(at: exportDir)
        }
        _ = try await ExportRenderer().exportPackage(project: loaded, config: loaded.exportConfig, to: exportDir)
        for file in ["annotated.png", "instructions.md", "annotations.json"] {
            XCTAssertTrue(FileManager.default.fileExists(atPath: exportDir.appendingPathComponent(file).path))
        }
    }

    /// before/after と variants の空状態から開く同梱見本。どちらも変更・Do Not Change・（variants は）対応を
    /// 1 件ずつ持つ最小の実装契約で、開いたまま書き出せることをここで保証する。
    @MainActor
    func testGenerateFirstContractModeSamples() throws {
        let out = try sampleOutputDirectory()
        let scratch = try scratchDirectory()

        let samples: [(String, ProjectDocument)] = [
            ("FirstContract-BeforeAfter", try makeFirstContractBeforeAfterProject(scratch: scratch)),
            ("FirstContract-Variants", try makeFirstContractVariantsProject(scratch: scratch))
        ]
        for (name, project) in samples {
            let pkg = out.appendingPathComponent("\(name).patchlens", isDirectory: true)
            let loaded = try saveAndReload(project, to: pkg)
            try assertSelfContained(loaded, packageURL: pkg)
            XCTAssertEqual(loaded.annotations.filter(\.doNotChange).count, 1, name)

            let viewModel = ProjectViewModel()
            viewModel.project = loaded
            let warnings = ReadabilityDiagnostics().run(on: loaded, config: loaded.exportConfig)
                .filter { $0.severity != .info }.map(\.message)
            XCTAssertEqual(warnings, [], "\(name) must be exportable as-is")
            XCTAssertTrue(viewModel.exportReadiness.canExport, name)
        }
    }

    private func makeFirstContractBeforeAfterProject(scratch: URL) throws -> ProjectDocument {
        let width = 1200, height = 800
        let beforeURL = scratch.appendingPathComponent("dashboard-before@2x.png")
        let afterURL = scratch.appendingPathComponent("dashboard-after@2x.png")
        try drawDashboard(at: beforeURL, width: width, height: height, accent: CGColor(red: 0.6, green: 0.6, blue: 0.6, alpha: 1))
        try drawDashboard(at: afterURL, width: width, height: height, accent: CGColor(red: 0.15, green: 0.4, blue: 0.9, alpha: 1),
                          quickActions: true)

        func rect(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat) -> RectValue {
            RectValue(x: x, y: y, width: w, height: h)
        }
        let before = ImageAsset(id: "before", role: .before, path: beforeURL.path,
                                width: width, height: height, scale: 2,
                                alignmentOffset: PointValue(x: 0, y: 0))
        let after = ImageAsset(id: "after", role: .after, path: afterURL.path,
                               width: width, height: height, scale: 2,
                               alignmentOffset: PointValue(x: 0, y: 0))

        // drawDashboard の要素位置（Image Coordinate）: ヘッダー (0,0,1200,80)（A1 はサイドバー右側の部分）、
        // サイドバー (0,80,192,720)、クイックアクションカード (240,560,400,120)（after のみ）。
        let annotations = [
            Annotation(
                id: "A1", type: .style, mode: .beforeAfter,
                targetRect: nil,
                beforeRect: rect(192, 0, 1008, 80), afterRect: rect(192, 0, 1008, 80),
                callout: nil,
                instruction: "Give the header bar the brand-blue accent shown in the after image.",
                before: "Gray header bar.",
                after: "Brand-blue header bar.",
                priority: .high, classification: "changed", doNotChange: false,
                tags: ["header", "color"], status: .confirmed, shape: .rect),
            Annotation(
                id: "A2", type: .add, mode: .beforeAfter,
                targetRect: nil,
                beforeRect: nil, afterRect: rect(240, 560, 400, 120),
                callout: nil,
                instruction: "Add the \"Quick actions\" card below the content cards.",
                before: "No quick-actions card.",
                after: "A quick-actions card sits below the content cards.",
                priority: .medium, classification: "added", doNotChange: false,
                tags: ["card", "add"], status: .confirmed, shape: .rect),
            Annotation(
                id: "A3", type: .constraint, mode: .beforeAfter,
                targetRect: nil,
                beforeRect: rect(0, 80, 192, 720), afterRect: rect(0, 80, 192, 720),
                callout: nil,
                instruction: "Keep the sidebar navigation, its order and its labels unchanged.",
                before: nil, after: nil,
                priority: .high, classification: nil, doNotChange: true,
                tags: ["nav"], status: .confirmed, shape: .rect,
                constraintReason: .layoutLock)
        ]

        let zoomInsets = [
            ZoomInset(id: "Z1", annotationId: "A1", title: "Header accent",
                      beforeCropRect: rect(192, 0, 600, 120), afterCropRect: rect(192, 0, 600, 120),
                      variantCropRects: nil, magnification: 2.0,
                      caption: "Header color before and after")
        ]

        return ProjectDocument(
            id: UUID(uuidString: "55555555-5555-5555-5555-555555555555")!,
            schemaVersion: "1.3.0",
            title: "First before/after contract",
            goal: "Bring the dashboard in line with the after image: blue header and a quick-actions card. Keep the sidebar as it is.",
            screenName: "Dashboard",
            preparedBy: "PatchLens sample",
            mode: .beforeAfter,
            images: [before, after],
            annotations: annotations,
            diffGroups: [],
            zoomInsets: zoomInsets,
            relations: [],
            correspondences: [],
            directives: [],
            redactions: [],
            verifyImageRef: nil,
            verdicts: [],
            round: 1,
            roundHistory: [],
            exportConfig: .default)
    }

    private func makeFirstContractVariantsProject(scratch: URL) throws -> ProjectDocument {
        let webW = 1440, webH = 900
        let appW = 390, appH = 844
        let webURL = scratch.appendingPathComponent("login-web@2x.png")
        let appURL = scratch.appendingPathComponent("login-app@3x.png")
        try drawLoginScreen(at: webURL, width: webW, height: webH)
        try drawLoginScreen(at: appURL, width: appW, height: appH)

        func rect(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat) -> RectValue {
            RectValue(x: x, y: y, width: w, height: h)
        }
        let web = ImageAsset(id: "web", role: .source, path: webURL.path,
                             width: webW, height: webH, scale: 2, alignmentOffset: nil,
                             variant: VariantRef(key: "web", label: "Web"))
        let app = ImageAsset(id: "app", role: .source, path: appURL.path,
                             width: appW, height: appH, scale: 3, alignmentOffset: nil,
                             variant: VariantRef(key: "app", label: "App"))

        // drawLoginScreen の要素位置（Image Coordinate）: Web はロゴ (496,220,120,32)・主ボタン (496,532,448,44)、
        // App はロゴ (94,204,120,32)・主ボタン (94,496,202,44)。
        let annotations = [
            Annotation(
                id: "A1", type: .spacing, mode: .variants,
                targetRect: nil, beforeRect: nil, afterRect: nil,
                callout: nil,
                instruction: "Increase the space above the primary button to 32px on both platforms.",
                before: nil, after: nil,
                priority: .high, classification: nil, doNotChange: false,
                tags: ["spacing", "button"], status: .confirmed, shape: .rect,
                variantRects: [
                    VariantRect(variantKey: "web", rect: rect(496, 532, 448, 44), callout: nil),
                    VariantRect(variantKey: "app", rect: rect(94, 496, 202, 44), callout: nil)
                ],
                variantInstructions: nil),
            Annotation(
                id: "A2", type: .constraint, mode: .variants,
                targetRect: nil, beforeRect: nil, afterRect: nil,
                callout: nil,
                instruction: "Keep the logo, its size and its position unchanged on both platforms.",
                before: nil, after: nil,
                priority: .high, classification: nil, doNotChange: true,
                tags: ["brand"], status: .confirmed, shape: .rect,
                constraintReason: .brandLock,
                variantRects: [
                    VariantRect(variantKey: "web", rect: rect(496, 220, 120, 32), callout: nil),
                    VariantRect(variantKey: "app", rect: rect(94, 204, 120, 32), callout: nil)
                ],
                variantInstructions: nil)
        ]

        let correspondences = [
            Correspondence(
                id: "C1",
                reference: CorrespondenceEndpoint(imageRef: ImageRef(kind: .variant, value: "web"), rect: rect(496, 532, 448, 44)),
                target: CorrespondenceEndpoint(imageRef: ImageRef(kind: .variant, value: "app"), rect: rect(94, 496, 202, 44)),
                parity: .shouldMatch,
                instruction: "Keep the primary button label identical on App and Web.",
                priority: .medium)
        ]

        return ProjectDocument(
            id: UUID(uuidString: "66666666-6666-6666-6666-666666666666")!,
            schemaVersion: "1.3.0",
            title: "First variants contract",
            goal: "Give the sign-in button the same room on Web and App. Keep the logo as it is on both.",
            screenName: "Login",
            preparedBy: "PatchLens sample",
            mode: .variants,
            images: [web, app],
            annotations: annotations,
            diffGroups: [],
            zoomInsets: [],
            relations: [],
            correspondences: correspondences,
            directives: [],
            redactions: [],
            verifyImageRef: nil,
            verdicts: [],
            round: 1,
            roundHistory: [],
            exportConfig: .default)
    }

    private func makeFirstContractProject(scratch: URL) throws -> ProjectDocument {
        let width = 1440, height = 900
        let srcURL = scratch.appendingPathComponent("login-screen@2x.png")
        try drawLoginScreen(at: srcURL, width: width, height: height)
        let source = ImageAsset(
            id: "source", role: .source, path: srcURL.path,
            width: width, height: height, scale: 2, alignmentOffset: nil)

        func rect(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat) -> RectValue {
            RectValue(x: x, y: y, width: w, height: h)
        }
        // drawLoginScreen の要素位置（Image Coordinate）: ロゴ (496,220,120,32)、
        // メール欄 (496,369,448,36)、主ボタン (496,532,448,44)。
        let annotations = [
            Annotation(
                id: "A1", type: .spacing, mode: .single,
                targetRect: rect(496, 532, 448, 44),
                beforeRect: nil, afterRect: nil, callout: nil,
                instruction: "Increase the space above the primary button from 8px to 32px.",
                before: "The button crowds the password field.",
                after: "The button has 32px of space above it.",
                priority: .high, classification: nil, doNotChange: false,
                tags: ["spacing", "button"], status: .confirmed, shape: .rect,
                numericDelta: NumericDelta(property: "margin-top", beforeValue: 8, afterValue: 32, unit: "px")),
            Annotation(
                id: "A2", type: .copy, mode: .single,
                targetRect: rect(496, 369, 448, 36),
                beforeRect: nil, afterRect: nil, callout: nil,
                instruction: "Change the email field placeholder to \"Work email\".",
                before: "Email",
                after: "Work email",
                priority: .medium, classification: nil, doNotChange: false,
                tags: ["copy"], status: .confirmed, shape: .rect),
            Annotation(
                id: "A3", type: .constraint, mode: .single,
                targetRect: rect(496, 220, 120, 32),
                beforeRect: nil, afterRect: nil, callout: nil,
                instruction: "Keep the logo, its size and its position unchanged.",
                before: nil, after: nil,
                priority: .high, classification: nil, doNotChange: true,
                tags: ["brand"], status: .confirmed, shape: .rect,
                constraintReason: .brandLock)
        ]

        let zoomInsets = [
            ZoomInset(id: "Z1", annotationId: "A1", title: "Button gap",
                      beforeCropRect: rect(480, 480, 480, 120), afterCropRect: nil,
                      variantCropRects: nil, magnification: 2.0,
                      caption: "Space above the primary button"),
            ZoomInset(id: "Z2", annotationId: "A2", title: "Email field",
                      beforeCropRect: rect(480, 355, 480, 64), afterCropRect: nil,
                      variantCropRects: nil, magnification: 2.0,
                      caption: "Placeholder text")
        ]

        return ProjectDocument(
            id: UUID(uuidString: "44444444-4444-4444-4444-444444444444")!,
            schemaVersion: "1.3.0",
            title: "First contract",
            goal: "Give the sign-in button room and clarify the email field. Keep the logo as it is.",
            screenName: "Login",
            preparedBy: "PatchLens sample",
            mode: .single,
            images: [source],
            annotations: annotations,
            diffGroups: [],
            zoomInsets: zoomInsets,
            relations: [],
            correspondences: [],
            directives: [],
            redactions: [],
            verifyImageRef: nil,
            verdicts: [],
            round: 1,
            roundHistory: [],
            exportConfig: .default)
    }

    // MARK: - Round-trip helper

    private func saveAndReload(_ project: ProjectDocument, to pkg: URL) throws -> ProjectDocument {
        let store = ProjectStore()
        if FileManager.default.fileExists(atPath: pkg.path) {
            try FileManager.default.removeItem(at: pkg)
        }
        try store.save(project, to: pkg)
        return try store.load(from: pkg)
    }

    /// パッケージが自己完結（images/ に PNG 同梱・project.json は相対パス）であることを検証する。
    private func assertSelfContained(_ loaded: ProjectDocument, packageURL: URL) throws {
        let raw = try String(contentsOf: packageURL.appendingPathComponent("project.json"), encoding: .utf8)
        let json = raw.replacingOccurrences(of: "\\/", with: "/")
        XCTAssertFalse(json.contains(FileManager.default.temporaryDirectory.path),
                       "project.json must not leak the scratch source directory")
        for asset in loaded.images {
            XCTAssertTrue(FileManager.default.fileExists(atPath: asset.path),
                          "resolved image must exist on disk: \(asset.path)")
            XCTAssertTrue(asset.path.hasPrefix(packageURL.path),
                          "resolved image must live inside the package: \(asset.path)")
        }
    }

    // MARK: - AllAnnotations (single) project

    private func makeAllAnnotationsSingleProject(scratch: URL) throws -> (ProjectDocument, Set<AnnotationType>) {
        let width = 1440, height = 900
        let srcURL = scratch.appendingPathComponent("login-screen@2x.png")
        try drawLoginScreen(at: srcURL, width: width, height: height)

        let source = ImageAsset(
            id: "source", role: .source, path: srcURL.path,
            width: width, height: height, scale: 2, alignmentOffset: nil)

        func rect(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat) -> RectValue {
            RectValue(x: x, y: y, width: w, height: h)
        }
        func callout(at p: PointValue, from a: PointValue, to b: PointValue) -> Callout {
            Callout(labelPosition: p, arrowStart: a, arrowEnd: b)
        }

        var annotations: [Annotation] = []

        // A1 layout — high, callout + tags, Japanese instruction
        annotations.append(Annotation(
            id: "A1", type: .layout, mode: .single,
            targetRect: rect(80, 80, 1280, 120),
            beforeRect: nil, afterRect: nil,
            callout: callout(at: PointValue(x: 1380, y: 90),
                             from: PointValue(x: 1360, y: 110), to: PointValue(x: 1000, y: 140)),
            instruction: "ロゴとフォームを幅480pxの単一カラムに中央寄せする。現在は横幅いっぱいに広がっている。",
            before: "Header content stretches edge to edge.",
            after: "Header content is centered in a constrained column.",
            priority: .high, classification: nil, doNotChange: false,
            tags: ["layout", "header"], status: .confirmed, shape: .rect))

        // A2 spacing — high, numericDelta, Japanese instruction
        annotations.append(Annotation(
            id: "A2", type: .spacing, mode: .single,
            targetRect: rect(660, 520, 360, 48),
            beforeRect: nil, afterRect: nil,
            callout: nil,
            instruction: "プライマリボタン上部の余白を 8px から 24px に広げる。",
            before: "The primary button is too close to the password field.",
            after: "The primary button has comfortable spacing below the password field.",
            priority: .high, classification: nil, doNotChange: false,
            tags: ["spacing", "button"], status: .confirmed, shape: .rect,
            numericDelta: NumericDelta(property: "margin-top", beforeValue: 8, afterValue: 24, unit: "px")))

        // A3 copy — medium, before/after text, English instruction (mixed-language sample)
        annotations.append(Annotation(
            id: "A3", type: .copy, mode: .single,
            targetRect: rect(660, 440, 360, 24),
            beforeRect: nil, afterRect: nil,
            callout: nil,
            instruction: "Replace the helper text with: \"Use your email and password to sign in.\"",
            before: "Sign in to your account to continue.",
            after: "Use your email and password to sign in.",
            priority: .medium, classification: nil, doNotChange: false,
            tags: ["copy", "helper-text"], status: .confirmed, shape: .text))

        // A4 style — medium, numericDelta (border-radius), shape rect
        annotations.append(Annotation(
            id: "A4", type: .style, mode: .single,
            targetRect: rect(660, 520, 360, 48),
            beforeRect: nil, afterRect: nil,
            callout: nil,
            instruction: "プライマリボタンの角丸を 12px にし、塗りをブランドブルー(#2563EB)にする。",
            before: "Square button with a flat gray fill.",
            after: "Rounded button with the brand blue fill.",
            priority: .medium, classification: nil, doNotChange: false,
            tags: ["style", "button"], status: .confirmed, shape: .rect,
            numericDelta: NumericDelta(property: "border-radius", beforeValue: 0, afterValue: 12, unit: "px")))

        // A5 move — destinationRect + moveDelta, arrow shape, EN+JA
        annotations.append(Annotation(
            id: "A5", type: .move, mode: .single,
            targetRect: rect(80, 40, 200, 40),
            beforeRect: nil, afterRect: nil,
            callout: nil,
            instruction: "「ヘルプが必要ですか?」リンクを左上からフォーム右下へ移動する。",
            before: "Help link sits in the header.",
            after: "Help link sits under the sign-in button.",
            priority: .low, classification: nil, doNotChange: false,
            tags: ["move"], status: .confirmed, shape: .arrow,
            destinationRect: rect(820, 600, 200, 40),
            moveDelta: MoveDelta(dx: 740, dy: 560)))

        // A6 move — destinationAnchor only (no rect/delta)
        annotations.append(Annotation(
            id: "A6", type: .move, mode: .single,
            targetRect: rect(80, 820, 240, 32),
            beforeRect: nil, afterRect: nil,
            callout: nil,
            instruction: "Move the legal footer text below the sign-in form.",
            before: "Footer is pinned to the bottom-left corner.",
            after: "Footer follows the form content.",
            priority: .low, classification: nil, doNotChange: false,
            tags: ["move", "footer"], status: .confirmed, shape: .arrow,
            destinationAnchor: DestinationAnchor(relativeTo: "sign-in form", placement: .below)))

        // A7 resize — numericDelta (width), EN+JA
        annotations.append(Annotation(
            id: "A7", type: .resize, mode: .single,
            targetRect: rect(660, 360, 360, 48),
            beforeRect: nil, afterRect: nil,
            callout: nil,
            instruction: "メール入力欄を幅480pxのフォームカラムいっぱいに広げる。",
            before: "Email input is 360px wide.",
            after: "Email input fills the 480px column.",
            priority: .medium, classification: nil, doNotChange: false,
            tags: ["resize", "input"], status: .confirmed, shape: .rect,
            numericDelta: NumericDelta(property: "width", beforeValue: 360, afterValue: 480, unit: "px")))

        // A8 add — candidate status (out-of-output check)
        annotations.append(Annotation(
            id: "A8", type: .add, mode: .single,
            targetRect: rect(660, 580, 360, 24),
            beforeRect: nil, afterRect: nil,
            callout: nil,
            instruction: "プライマリボタンの下に「パスワードをお忘れですか?」リンクを追加する。",
            before: "There is no password recovery affordance.",
            after: "A recovery link is available below the button.",
            priority: .medium, classification: nil, doNotChange: false,
            tags: ["add", "link"], status: .candidate, shape: .text))

        // A9 remove — ignored status (out-of-output check)
        annotations.append(Annotation(
            id: "A9", type: .remove, mode: .single,
            targetRect: rect(660, 660, 360, 40),
            beforeRect: nil, afterRect: nil,
            callout: nil,
            instruction: "Remove the social-login divider; it is redundant with the buttons below.",
            before: "A redundant divider separates the form and social buttons.",
            after: "The divider is gone.",
            priority: .low, classification: nil, doNotChange: false,
            tags: ["remove"], status: .ignored,
            exclusionReason: "Keep the existing social-login divider for this iteration.", shape: .rect))

        // A10 replace — before/after, EN+JA
        annotations.append(Annotation(
            id: "A10", type: .replace, mode: .single,
            targetRect: rect(660, 700, 360, 48),
            beforeRect: nil, afterRect: nil,
            callout: nil,
            instruction: "「Googleで続行」ボタンをアウトライン版に差し替える。",
            before: "Solid filled Google button.",
            after: "Outlined Google button matching the form style.",
            priority: .medium, classification: nil, doNotChange: false,
            tags: ["replace", "oauth"], status: .confirmed, shape: .rect))

        // A11 constraint — doNotChange + constraintReason (brandLock)
        annotations.append(Annotation(
            id: "A11", type: .constraint, mode: .single,
            targetRect: rect(80, 80, 200, 60),
            beforeRect: nil, afterRect: nil,
            callout: nil,
            instruction: "ロゴマーク・配色・縦横比は変更しないこと。",
            before: nil, after: nil,
            priority: .high, classification: nil, doNotChange: true,
            tags: ["constraint", "brand"], status: .confirmed, shape: .rect,
            constraintReason: .brandLock))

        // A12 constraint — doNotChange + constraintReason (legalLock), EN only
        annotations.append(Annotation(
            id: "A12", type: .constraint, mode: .single,
            targetRect: rect(80, 820, 600, 32),
            beforeRect: nil, afterRect: nil,
            callout: nil,
            instruction: "Keep the legal disclaimer text verbatim; wording is approved by legal.",
            before: nil, after: nil,
            priority: .high, classification: nil, doNotChange: true,
            tags: ["constraint", "legal"], status: .confirmed, shape: .rect,
            constraintReason: .legalLock))

        // A13 behavior — behaviorSpec, EN+JA
        annotations.append(Annotation(
            id: "A13", type: .behavior, mode: .single,
            targetRect: rect(660, 520, 360, 48),
            beforeRect: nil, afterRect: nil,
            callout: nil,
            instruction: "フォームが不正な間はサインインボタンを無効化し、インラインエラーを表示する。",
            before: "Button is always enabled.",
            after: "Button is disabled until the form is valid.",
            priority: .high, classification: nil, doNotChange: false,
            tags: ["behavior", "validation"], status: .confirmed, shape: .rect,
            behaviorSpec: BehaviorSpec(trigger: .submit, condition: "form invalid",
                                       action: "disable submit button and show an inline error message")))

        // A14 note — free text, EN only
        annotations.append(Annotation(
            id: "A14", type: .note, mode: .single,
            targetRect: rect(660, 320, 360, 360),
            beforeRect: nil, afterRect: nil,
            callout: nil,
            instruction: "Overall: aim for a calmer, more trustworthy feel — fewer borders, more whitespace.",
            before: nil, after: nil,
            priority: .low, classification: nil, doNotChange: false,
            tags: ["note"], status: .confirmed, shape: .text))

        // ZoomInsets (small-target magnification)
        let zoomInsets = [
            ZoomInset(id: "Z1", annotationId: "A2", title: "Button gap",
                      beforeCropRect: rect(640, 500, 400, 100), afterCropRect: nil,
                      variantCropRects: nil, magnification: 3.0,
                      caption: "8px → 24px の余白差を拡大表示"),
            ZoomInset(id: "Z2", annotationId: "A4", title: "Corner radius",
                      beforeCropRect: rect(640, 500, 400, 90), afterCropRect: nil,
                      variantCropRects: nil, magnification: 4.0,
                      caption: "角丸 0 → 12px")
        ]

        // Relations between annotations (do-relate vs constraint)
        let relations = [
            Relation(id: "R1", from: "A7", to: "A2", kind: .matchSize, axis: nil,
                     note: "Match the button width to the email input width.", value: "480px"),
            Relation(id: "R2", from: "A1", to: "A14", kind: .align, axis: .horizontalCenter,
                     note: "Center the note block under the header.")
        ]

        // Project directive (global design intent)
        let directives = [
            ProjectDirective(
                id: "D1", type: .modernize,
                referenceStyle: ReferenceStyle(named: .stripeClean, referenceImageId: nil,
                                               note: "Trustworthy, generous spacing."),
                tokenIntents: [
                    TokenIntent(token: "border-radius", direction: "increase", target: "12px", scale: nil),
                    TokenIntent(token: "density", direction: "comfortable", target: nil, scale: nil)
                ],
                appliesTo: .wholeImage,
                excludes: ["A11", "A12"],
                doNot: ["Do not introduce new brand colors."],
                acceptanceCriteria: [
                    "All inputs share one corner radius.",
                    "Logo and legal text are unchanged."
                ],
                priority: .medium,
                note: "Global modernize pass; keep brand and legal locks intact.")
        ]

        // Redaction (blur a PII-like region)
        let redactions = [
            Redaction(id: "M1", rect: rect(660, 360, 360, 48), style: .blur, radius: 14)
        ]

        let project = ProjectDocument(
            id: UUID(uuidString: "11111111-1111-1111-1111-111111111111")!,
            schemaVersion: "1.3.0",
            title: "Login screen refinement",
            goal: "ログイン画面を刷新する。落ち着いたレイアウト・余白の改善・コピーの明確化を行いつつ、ブランド要素と法務文言は固定する。",
            screenName: "Login",
            preparedBy: "Design Review",
            mode: .single,
            images: [source],
            annotations: annotations,
            diffGroups: [],
            zoomInsets: zoomInsets,
            relations: relations,
            correspondences: [],
            directives: directives,
            redactions: redactions,
            verifyImageRef: nil,
            verdicts: [],
            round: 1,
            roundHistory: [],
            exportConfig: .default)

        let expectedTypes = Set(AnnotationType.allCases)
        return (project, expectedTypes)
    }

    // MARK: - BeforeAfter project

    private func makeBeforeAfterProject(scratch: URL) throws -> ProjectDocument {
        let width = 1200, height = 800
        let beforeURL = scratch.appendingPathComponent("dashboard-before@2x.png")
        let afterURL = scratch.appendingPathComponent("dashboard-after@2x.png")
        try drawDashboard(at: beforeURL, width: width, height: height, accent: CGColor(red: 0.6, green: 0.6, blue: 0.6, alpha: 1))
        try drawDashboard(at: afterURL, width: width, height: height, accent: CGColor(red: 0.15, green: 0.4, blue: 0.9, alpha: 1))

        func rect(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat) -> RectValue {
            RectValue(x: x, y: y, width: w, height: h)
        }

        let before = ImageAsset(id: "before", role: .before, path: beforeURL.path,
                                width: width, height: height, scale: 2,
                                alignmentOffset: PointValue(x: 0, y: 0))
        let after = ImageAsset(id: "after", role: .after, path: afterURL.path,
                               width: width, height: height, scale: 2,
                               alignmentOffset: PointValue(x: 0, y: 0))

        let annotations = [
            Annotation(
                id: "A1", type: .style, mode: .beforeAfter,
                targetRect: nil,
                beforeRect: rect(40, 40, 360, 80), afterRect: rect(40, 40, 360, 80),
                callout: nil,
                instruction: "ヘッダーバーにブランドブルーのアクセントが付いた。同じアクセントカラートークンを適用する。",
                before: "Gray header bar.",
                after: "Brand-blue header bar.",
                priority: .high, classification: "changed", doNotChange: false,
                tags: ["header", "color"], status: .confirmed, shape: .rect),
            Annotation(
                id: "A2", type: .add, mode: .beforeAfter,
                targetRect: nil,
                beforeRect: nil, afterRect: rect(880, 120, 280, 140),
                callout: nil,
                instruction: "Add the new \"Quick actions\" card that appears in the after image.",
                before: "No quick-actions card.",
                after: "A quick-actions card sits in the top-right.",
                priority: .medium, classification: "added", doNotChange: false,
                tags: ["card", "add"], status: .confirmed, shape: .rect),
            Annotation(
                id: "A3", type: .remove, mode: .beforeAfter,
                targetRect: nil,
                beforeRect: rect(40, 680, 1120, 60), afterRect: nil,
                callout: nil,
                instruction: "before 画像にのみ表示されるプロモーションバナーを削除する。",
                before: "A promo banner occupies the footer.",
                after: "The footer banner is gone.",
                priority: .low, classification: "removed", doNotChange: false,
                tags: ["banner", "remove"], status: .confirmed, shape: .rect),
            Annotation(
                id: "A4", type: .constraint, mode: .beforeAfter,
                targetRect: nil,
                beforeRect: rect(40, 140, 200, 480), afterRect: rect(40, 140, 200, 480),
                callout: nil,
                instruction: "左ナビゲーションの並び順とラベルは変更しないこと。",
                before: nil, after: nil,
                priority: .high, classification: nil, doNotChange: true,
                tags: ["constraint", "nav"], status: .confirmed, shape: .rect,
                constraintReason: .layoutLock)
        ]

        let diffGroups = [
            DiffGroup(id: "G1", status: .confirmed, beforeRect: rect(40, 40, 360, 80),
                      afterRect: rect(40, 40, 360, 80), diffPixels: 12_400,
                      classification: "changed", confidence: 0.92),
            DiffGroup(id: "G2", status: .candidate, beforeRect: nil,
                      afterRect: rect(880, 120, 280, 140), diffPixels: 38_900,
                      classification: "added", confidence: 0.81),
            DiffGroup(id: "G3", status: .confirmed, beforeRect: rect(40, 680, 1120, 60),
                      afterRect: nil, diffPixels: 21_300,
                      classification: "removed", confidence: 0.77),
            DiffGroup(id: "G4", status: .candidate, beforeRect: rect(620, 300, 120, 40),
                      afterRect: rect(620, 300, 120, 40), diffPixels: 900,
                      classification: "unknown", confidence: 0.41)
        ]

        let zoomInsets = [
            ZoomInset(id: "Z1", annotationId: "A1", title: "Header accent",
                      beforeCropRect: rect(20, 20, 420, 120), afterCropRect: rect(20, 20, 420, 120),
                      variantCropRects: nil, magnification: 2.5,
                      caption: "ヘッダー配色の before/after を拡大")
        ]

        return ProjectDocument(
            id: UUID(uuidString: "22222222-2222-2222-2222-222222222222")!,
            schemaVersion: "1.3.0",
            title: "Dashboard before/after review",
            goal: "ダッシュボードを承認済みリデザインに合わせる。ヘッダーのアクセント適用、クイックアクションカードの追加、プロモバナーの削除を行う。",
            screenName: "Dashboard",
            preparedBy: "Design Review",
            mode: .beforeAfter,
            images: [before, after],
            annotations: annotations,
            diffGroups: diffGroups,
            zoomInsets: zoomInsets,
            relations: [],
            correspondences: [],
            directives: [],
            redactions: [],
            verifyImageRef: nil,
            verdicts: [],
            round: 1,
            roundHistory: [],
            exportConfig: .default)
    }

    // MARK: - Variants project

    private func makeVariantsProject(scratch: URL) throws -> ProjectDocument {
        let webW = 1440, webH = 900
        let appW = 390, appH = 844
        let webURL = scratch.appendingPathComponent("settings-web@2x.png")
        let appURL = scratch.appendingPathComponent("settings-app@3x.png")
        try drawDashboard(at: webURL, width: webW, height: webH, accent: CGColor(red: 0.15, green: 0.4, blue: 0.9, alpha: 1))
        try drawLoginScreen(at: appURL, width: appW, height: appH)

        func rect(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat) -> RectValue {
            RectValue(x: x, y: y, width: w, height: h)
        }

        let web = ImageAsset(id: "web", role: .source, path: webURL.path,
                             width: webW, height: webH, scale: 2, alignmentOffset: nil,
                             variant: VariantRef(key: "web", label: "Web"))
        let app = ImageAsset(id: "app", role: .source, path: appURL.path,
                             width: appW, height: appH, scale: 3, alignmentOffset: nil,
                             variant: VariantRef(key: "app", label: "App"))

        let annotations = [
            Annotation(
                id: "A1", type: .style, mode: .variants,
                targetRect: nil, beforeRect: nil, afterRect: nil,
                callout: nil,
                instruction: "両プラットフォームでプライマリボタンをブランドブルーにする。",
                before: nil, after: nil,
                priority: .high, classification: nil, doNotChange: false,
                tags: ["style", "button"], status: .confirmed, shape: .rect,
                variantRects: [
                    VariantRect(variantKey: "web", rect: rect(1080, 60, 280, 48), callout: nil),
                    VariantRect(variantKey: "app", rect: rect(40, 760, 310, 52), callout: nil)
                ],
                variantInstructions: [
                    VariantInstruction(variantKey: "app", instruction: "On App, make the button full-bleed with 16px side insets.")
                ]),
            Annotation(
                id: "A2", type: .spacing, mode: .variants,
                targetRect: nil, beforeRect: nil, afterRect: nil,
                callout: nil,
                instruction: "Use the same 16px vertical rhythm between list rows on both platforms.",
                before: nil, after: nil,
                priority: .medium, classification: nil, doNotChange: false,
                tags: ["spacing", "list"], status: .confirmed, shape: .rect,
                variantRects: [
                    VariantRect(variantKey: "web", rect: rect(40, 200, 600, 400), callout: nil),
                    VariantRect(variantKey: "app", rect: rect(20, 120, 350, 500), callout: nil)
                ],
                variantInstructions: nil),
            Annotation(
                id: "A3", type: .constraint, mode: .variants,
                targetRect: nil, beforeRect: nil, afterRect: nil,
                callout: nil,
                instruction: "プラットフォーム固有のナビゲーション（Webのタブ／Appのボトムバー）は変更しないこと。",
                before: nil, after: nil,
                priority: .high, classification: nil, doNotChange: true,
                tags: ["constraint", "nav"], status: .confirmed, shape: .rect,
                constraintReason: .accessibility,
                variantRects: [
                    VariantRect(variantKey: "web", rect: rect(0, 0, webW.cg, 60), callout: nil),
                    VariantRect(variantKey: "app", rect: rect(0, appH.cg - 80, appW.cg, 80), callout: nil)
                ],
                variantInstructions: nil)
        ]

        func endpoint(_ key: String, _ r: RectValue) -> CorrespondenceEndpoint {
            CorrespondenceEndpoint(imageRef: ImageRef(kind: .variant, value: key), rect: r)
        }

        let correspondences = [
            Correspondence(
                id: "C1",
                reference: endpoint("web", rect(1080, 60, 280, 48)),
                target: endpoint("app", rect(40, 760, 310, 52)),
                parity: .shouldMatch,
                instruction: "Keep the primary button label identical across platforms.",
                priority: .high),
            Correspondence(
                id: "C2",
                reference: endpoint("web", rect(40, 120, 200, 32)),
                target: endpoint("app", rect(20, 60, 200, 28)),
                parity: .missing,
                instruction: "The \"Account\" section header exists on Web but is missing on App — add it.",
                priority: .medium),
            Correspondence(
                id: "C3",
                reference: endpoint("web", rect(40, 640, 600, 40)),
                target: endpoint("app", rect(20, 680, 350, 40)),
                parity: .mismatch,
                instruction: "The footer copy differs between platforms — align App to the Web wording.",
                priority: .low),
            Correspondence(
                id: "C4",
                reference: endpoint("web", rect(1180, 820, 200, 40)),
                target: endpoint("app", rect(20, 800, 200, 36)),
                parity: .extra,
                instruction: "App shows a debug badge that Web does not — remove it.",
                priority: .medium)
        ]

        let redactions = [
            Redaction(id: "M1", rect: rect(40, 200, 600, 48), style: .blur, radius: 16)
        ]

        return ProjectDocument(
            id: UUID(uuidString: "33333333-3333-3333-3333-333333333333")!,
            schemaVersion: "1.3.0",
            title: "Settings parity (Web vs App)",
            goal: "Web と App の設定画面をそろえる。ボタンスタイルの共通化、余白の統一、セクション構成の一致を図りつつ、プラットフォーム固有のナビゲーションは尊重する。",
            screenName: "Settings",
            preparedBy: "Design Review",
            mode: .variants,
            images: [web, app],
            annotations: annotations,
            diffGroups: [],
            zoomInsets: [],
            relations: [],
            correspondences: correspondences,
            directives: [],
            redactions: redactions,
            verifyImageRef: nil,
            verdicts: [],
            round: 1,
            roundHistory: [],
            exportConfig: .default)
    }

    // MARK: - Synthetic PNG drawing

    /// 簡単なログイン画面風の合成 PNG を描く（中央のフォーム・入力欄・ボタン）。
    private func drawLoginScreen(at url: URL, width: Int, height: Int) throws {
        try drawPNG(at: url, width: width, height: height) { ctx in
            // background
            ctx.setFillColor(CGColor(red: 0.97, green: 0.97, blue: 0.98, alpha: 1))
            ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))

            let w = CGFloat(width), h = CGFloat(height)
            let formW = min(480, w * 0.6)
            let formX = (w - formW) / 2
            // card
            ctx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
            ctx.fill(CGRect(x: formX, y: h * 0.25, width: formW, height: h * 0.5))

            // logo
            ctx.setFillColor(CGColor(red: 0.15, green: 0.4, blue: 0.9, alpha: 1))
            ctx.fill(CGRect(x: formX + 16, y: h * 0.72, width: 120, height: 32))

            // inputs (drawn top-down in flipped space → use upper part)
            ctx.setFillColor(CGColor(red: 0.9, green: 0.91, blue: 0.93, alpha: 1))
            ctx.fill(CGRect(x: formX + 16, y: h * 0.55, width: formW - 32, height: 36))
            ctx.fill(CGRect(x: formX + 16, y: h * 0.47, width: formW - 32, height: 36))

            // primary button
            ctx.setFillColor(CGColor(red: 0.4, green: 0.45, blue: 0.55, alpha: 1))
            ctx.fill(CGRect(x: formX + 16, y: h * 0.36, width: formW - 32, height: 44))
        }
    }

    /// 簡単なダッシュボード風の合成 PNG を描く（サイドバー・ヘッダー・カード）。
    /// `quickActions` はコンテンツカードの下にクイックアクションカードを足す（before/after 見本の after 用）。
    private func drawDashboard(at url: URL, width: Int, height: Int, accent: CGColor, quickActions: Bool = false) throws {
        try drawPNG(at: url, width: width, height: height) { ctx in
            let w = CGFloat(width), h = CGFloat(height)
            ctx.setFillColor(CGColor(red: 0.96, green: 0.97, blue: 0.98, alpha: 1))
            ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))

            // header
            ctx.setFillColor(accent)
            ctx.fill(CGRect(x: 0, y: h - 80, width: w, height: 80))

            // sidebar
            ctx.setFillColor(CGColor(red: 0.2, green: 0.22, blue: 0.26, alpha: 1))
            ctx.fill(CGRect(x: 0, y: 0, width: max(120, w * 0.16), height: h - 80))

            // content cards
            ctx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
            let cardX = w * 0.2
            for row in 0..<3 {
                ctx.fill(CGRect(x: cardX, y: h - 200 - CGFloat(row) * 160, width: w * 0.7, height: 120))
            }
            if quickActions {
                ctx.setFillColor(CGColor(red: 0.86, green: 0.91, blue: 1, alpha: 1))
                ctx.fill(CGRect(x: cardX, y: h - 680, width: 400, height: 120))
            }
        }
    }

    /// CGContext を用意し、`draw` で描画させて PNG として書き出す共通ヘルパー。
    private func drawPNG(at url: URL, width: Int, height: Int, draw: (CGContext) -> Void) throws {
        let cs = CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                  bytesPerRow: 0, space: cs,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else {
            throw PatchLensError.imageLoadFailed
        }
        draw(ctx)
        guard let image = ctx.makeImage() else { throw PatchLensError.imageLoadFailed }
        guard let dest = CGImageDestinationCreateWithURL(
            url as CFURL, UTType.png.identifier as CFString, 1, nil) else {
            throw PatchLensError.fileWriteFailed(url)
        }
        CGImageDestinationAddImage(dest, image, nil)
        guard CGImageDestinationFinalize(dest) else { throw PatchLensError.fileWriteFailed(url) }
    }
}

private extension Int {
    /// Image Coordinate を組み立てるときに Int 寸法を CGFloat へ変換する糖衣。
    var cg: CGFloat { CGFloat(self) }
}
