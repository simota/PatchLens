import XCTest
@testable import PatchLens

/// Export 直後の手渡しシートが示す契約の一文と依頼文。
final class ExportHandoffTests: XCTestCase {

    private func annotation(_ id: String, doNotChange: Bool = false,
                            status: AnnotationStatus = .confirmed) -> Annotation {
        Annotation(
            id: id, type: doNotChange ? .constraint : .spacing, mode: .single,
            targetRect: RectValue(x: 0, y: 0, width: 10, height: 10),
            beforeRect: nil, afterRect: nil, callout: nil,
            instruction: "Instruction for \(id).",
            before: nil, after: nil, priority: .medium,
            classification: nil, doNotChange: doNotChange, tags: [], status: status
        )
    }

    private func handoff(_ annotations: [Annotation],
                         folderPath: String = "/tmp/Exports/Sign-in polish_2026-10-28_1804") -> ExportHandoff {
        var project = ProjectDocument.empty()
        project.annotations = annotations
        let folder = URL(fileURLWithPath: folderPath, isDirectory: true)
        func file(_ name: String) -> URL { folder.appendingPathComponent(name) }
        let result = ExportResult(
            folderURL: folder, readmePath: file("README.md"), manifestPath: file("manifest.json"),
            annotatedImagePath: file("annotated.png"), markdownPath: file("instructions.md"),
            annotationsJsonPath: file("annotations.json"))
        return ExportHandoff(project: project, result: result)
    }

    /// シートの Copy Image が annotated.png を指すこと（docs/spec/22）。
    func testKeepsAnnotatedImagePathForCopyImage() {
        let h = handoff([annotation("A1")])
        XCTAssertEqual(h.annotatedImagePath.path, "/tmp/Exports/Sign-in polish_2026-10-28_1804/annotated.png")
    }

    func testNamesTheProtectedAreasInSummaryAndRequest() {
        let h = handoff([annotation("A1"), annotation("A2"), annotation("A3", doNotChange: true)])
        XCTAssertEqual(h.summary, "2 changes requested · 1 protected area must not change (A3)")
        XCTAssertEqual(h.request,
            "Apply the UI change contract in `/tmp/Exports/Sign-in polish_2026-10-28_1804/README.md`. "
            + "Keep A3 unchanged. Report what you changed by ID.")
    }

    func testListsSeveralProtectedAreasAndSkipsUnconfirmedOnes() {
        let h = handoff([
            annotation("A1"),
            annotation("A2", doNotChange: true),
            annotation("A3", doNotChange: true),
            annotation("A4", doNotChange: true),
            annotation("A5", doNotChange: true, status: .candidate)
        ])
        XCTAssertEqual(h.summary, "1 change requested · 3 protected areas must not change (A2, A3, A4)")
        XCTAssertTrue(h.request.contains("Keep A2, A3, and A4 unchanged."), h.request)
    }

    func testLeavesOutTheProtectedSentenceWhenNothingIsProtected() {
        let h = handoff([annotation("A1")])
        XCTAssertEqual(h.summary, "1 change requested")
        XCTAssertFalse(h.request.contains("Keep"))
        XCTAssertTrue(h.request.hasSuffix("Report what you changed by ID."))
    }

    /// タイトル由来のバッククォートは Export フォルダ名に残る。依頼文のパスがスパンの途中で閉じない。
    func testKeepsAPathWithBackticksInsideOneCodeSpan() {
        let h = handoff([annotation("A1")], folderPath: "/tmp/Exports/Fix-`Login`-button_2026-10-31_1200")
        XCTAssertEqual(h.request,
            "Apply the UI change contract in ``/tmp/Exports/Fix-`Login`-button_2026-10-31_1200/README.md``. "
            + "Report what you changed by ID.")
    }

    func testCodeSpanPadsBackticksAtTheEdgesAndOutrunsTheLongestRun() {
        XCTAssertEqual(ExportHandoff.codeSpan("/a/b"), "`/a/b`")
        XCTAssertEqual(ExportHandoff.codeSpan("/a``b"), "```/a``b```")
        XCTAssertEqual(ExportHandoff.codeSpan("`x`"), "`` `x` ``")
    }
}
