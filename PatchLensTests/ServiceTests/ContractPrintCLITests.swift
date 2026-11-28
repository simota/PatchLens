import XCTest
@testable import PatchLens

/// `patchlens instructions`: .patchlens から Export と同じ instructions.md / annotations.json の本文を出す（docs/spec/23）。
final class ContractPrintCLITests: XCTestCase {

    private func project(images: [ImageAsset]) -> ProjectDocument {
        var project = ProjectDocument.empty()
        project.goal = "Give the sign-in button room."
        project.images = images
        project.annotations = [Annotation(
            id: "A1", type: .spacing, mode: .single,
            targetRect: RectValue(x: 10, y: 20, width: 30, height: 40),
            beforeRect: nil, afterRect: nil, callout: nil,
            instruction: "Increase the space above the button.",
            before: nil, after: nil, priority: .high,
            classification: nil, doNotChange: false, tags: [], status: .confirmed)]
        return project
    }

    private func asset(role: ImageAsset.Role, path: String, width: Int, height: Int, scale: Double = 2) -> ImageAsset {
        ImageAsset(id: UUID().uuidString, role: role, path: path, width: width, height: height, scale: scale)
    }

    func testParseArguments() {
        XCTAssertEqual(try ContractPrintCLI.parseArguments(["--project", "p.patchlens"]).get(),
                       ContractPrintOptions(projectPath: "p.patchlens", format: .markdown))
        XCTAssertEqual(try ContractPrintCLI.parseArguments(["--format", "json", "--project", "p"]).get().format, .json)
        XCTAssertEqual(try ContractPrintCLI.parseArguments(["--project", "p", "--format", "prompt"]).get().format, .prompt)
        func failure(_ args: [String]) -> String? {
            if case .failure(let error) = ContractPrintCLI.parseArguments(args) { return error.message }
            return nil
        }
        XCTAssertEqual(failure([]), "missing required --project <path.patchlens>")
        XCTAssertEqual(failure(["--project"]), "--project requires a value")
        XCTAssertEqual(failure(["--project", "p", "--format", "html"]), "--format must be markdown, json or prompt")
        XCTAssertEqual(failure(["--project", "p", "--project", "q"]), "--project specified more than once")
        XCTAssertEqual(failure(["--out", "x"]), "unrecognized argument: --out")
    }

    func testMarkdownMatchesTheExportRendererInputs() throws {
        let document = project(images: [asset(role: .source, path: "/p/images/source.png", width: 1440, height: 900)])
        let printed = try ContractPrintCLI.render(project: document, format: .markdown)
        let expected = try MarkdownRenderer().render(project: document, imageSize: CGSize(width: 1440, height: 900), scale: 2)
        XCTAssertEqual(printed, expected)
        XCTAssertTrue(printed.contains("Canvas: 1440 x 900 (image pixels, origin top-left), scale 2.0x"))
        XCTAssertTrue(printed.contains("### A1 - Spacing"))
    }

    func testMeasuredPixelSizeWinsOverRecordedSize() throws {
        let document = project(images: [asset(role: .source, path: "/p/images/source.png", width: 100, height: 100)])
        var asked: [String] = []
        let printed = try ContractPrintCLI.render(project: document, format: .json) { path in
            asked.append(path)
            return CGSize(width: 1440, height: 900)
        }
        XCTAssertEqual(asked, ["/p/images/source.png"])
        XCTAssertEqual(printed, String(decoding: try JSONRenderer().render(project: document, imageSize: CGSize(width: 1440, height: 900)), as: UTF8.self))
    }

    func testNoImagesMeansUnknownSize() throws {
        let document = project(images: [])
        XCTAssertEqual(try ContractPrintCLI.render(project: document, format: .markdown),
                       try MarkdownRenderer().render(project: document, imageSize: .zero, scale: nil))
    }

    func testRunReportsLoadFailures() {
        XCTAssertThrowsError(try ContractPrintCLI.run(
            options: ContractPrintOptions(projectPath: "/missing.patchlens", format: .markdown),
            loadProject: { _ in throw CocoaError(.fileNoSuchFile) })) {
            XCTAssertTrue(($0 as? AgentReportCLIError)?.message.hasPrefix("Failed to load project: /missing.patchlens") == true)
        }
    }

    /// `--format prompt` は Export の手渡しシートの Copy Chat Prompt と同じ文（instructions.md を埋め込む）。
    func testPromptEmbedsTheSameMarkdown() throws {
        var document = project(images: [asset(role: .source, path: "/p/images/source.png", width: 1440, height: 900)])
        document.annotations.append(Annotation(
            id: "A2", type: .constraint, mode: .single,
            targetRect: RectValue(x: 0, y: 0, width: 10, height: 10),
            beforeRect: nil, afterRect: nil, callout: nil,
            instruction: "Keep the logo.", before: nil, after: nil, priority: .medium,
            classification: nil, doNotChange: true, tags: [], status: .confirmed))
        let printed = try ContractPrintCLI.render(project: document, format: .prompt)
        let markdown = try ContractPrintCLI.render(project: document, format: .markdown)
        XCTAssertEqual(printed, AgentChatPrompt.render(instructionsMarkdown: markdown, mode: .single, protectedLabels: ["A2"]))
        XCTAssertTrue(printed.contains("Keep A2 unchanged"), printed)
    }
}
