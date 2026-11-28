import XCTest
@testable import PatchLens

/// エージェントの ID ごとの報告と契約の照合（docs/spec/23）。
final class AgentReportCheckTests: XCTestCase {

    // MARK: - Fixtures

    private func annotation(_ id: String, type: AnnotationType = .spacing, doNotChange: Bool = false,
                            status: AnnotationStatus = .confirmed, priority: AnnotationPriority = .medium) -> Annotation {
        Annotation(
            id: id, type: doNotChange ? .constraint : type, mode: .single,
            targetRect: RectValue(x: 0, y: 0, width: 10, height: 10),
            beforeRect: nil, afterRect: nil, callout: nil,
            instruction: "Instruction for \(id).",
            before: nil, after: nil, priority: priority,
            classification: nil, doNotChange: doNotChange, tags: [], status: status,
            exclusionReason: status == .ignored ? "Out of scope" : nil
        )
    }

    /// A1, A2 = 変更、A3 = 変更禁止（サイトの見本と同じ形）。
    private func signInProject(verdicts: [ConformanceVerdict] = []) -> ProjectDocument {
        var project = ProjectDocument.empty()
        project.annotations = [
            annotation("A1", priority: .high),
            annotation("A2", type: .copy),
            annotation("A3", doNotChange: true),
        ]
        project.verdicts = verdicts
        return project
    }

    private func check(_ report: String, _ project: ProjectDocument? = nil) throws -> AgentReportCheck {
        try AgentReportCheck.check(report: report, project: project ?? signInProject())
    }

    private func item(_ label: String, in check: AgentReportCheck) -> AgentReportCheck.Item? {
        check.items.first { $0.label == label }
    }

    // MARK: - Contract

    func testContractMatchesTheCompletionClauseOrder() {
        var project = signInProject()
        project.annotations.append(annotation("A4", type: .note))
        project.annotations.append(annotation("A5", status: .candidate))
        project.annotations.append(annotation("A6", priority: .high))
        project.correspondences = [Correspondence(
            id: "C1",
            reference: CorrespondenceEndpoint(imageRef: ImageRef(kind: .role, value: "before"), rect: RectValue(x: 0, y: 0, width: 1, height: 1)),
            target: CorrespondenceEndpoint(imageRef: ImageRef(kind: .role, value: "after"), rect: RectValue(x: 0, y: 0, width: 1, height: 1)),
            parity: .mismatch, instruction: "Match the header.")]
        let contract = AgentReportCheck.contractItems(of: project)
        // 変更は優先度順（A1, A6 が high）、対応、変更禁止。note と Needs work は報告対象外。
        XCTAssertEqual(contract.map(\.label), ["A1", "A6", "A2", "C1", "A3"])
        XCTAssertEqual(contract.map(\.role), [.change, .change, .change, .correspondence, .constraint])
    }

    /// instructions.md の結びが報告を求める ID と、照合の契約が同じであること（片方だけ変えると食い違う）。
    func testContractEqualsTheIDsTheCompletionClauseAsksFor() throws {
        var project = signInProject()
        project.annotations.insert(annotation("A9", type: .note), at: 1)
        project.annotations.append(annotation("A10", priority: .low))
        project.annotations.append(annotation("A11", doNotChange: true))
        project.annotations.append(annotation("A12", status: .ignored))
        let markdown = try MarkdownRenderer().render(project: project)
        let clause = try XCTUnwrap(markdown.components(separatedBy: "## When you are done\n").last)
        let asked = clause.split(separator: "\n").filter { $0.hasPrefix("- ") }.flatMap { line -> [String] in
            let ids = line.dropFirst(2).split(separator: ":").first ?? ""
            return ids.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }
        }
        XCTAssertEqual(asked, AgentReportCheck.contractItems(of: project).map(\.label))
        XCTAssertEqual(asked, ["A1", "A3", "A5", "A4", "A6"], "labels follow array order; the note becomes A2 and is skipped")
    }

    // MARK: - Clean report

    func testCompleteReportNeedsNoAttention() throws {
        let result = try check("""
        Here is what I did:
        - A1: Increased the space above the primary button to 32px.
        - A2: Changed the email placeholder to "Work email".
        - A3: Untouched.
        """)
        XCTAssertEqual(result.items.map(\.claim), [.changed, .changed, .unchanged])
        XCTAssertFalse(result.needsAttention)
        XCTAssertNil(result.followUpMessage())
        XCTAssertEqual(result.summary, "3 of 3 items reported · nothing needs attention")
        XCTAssertEqual(item("A1", in: result)?.evidence, [.init(line: 2, text: "- A1: Increased the space above the primary button to 32px.")])
    }

    func testSecondaryKeepClauseDoesNotTurnAChangeIntoUnchanged() throws {
        let result = try check("""
        A1: Increased the top margin to 32px and kept the button width.
        A2: Updated the placeholder; the label is preserved.
        A3: kept as is.
        """)
        XCTAssertEqual(result.items.map(\.claim), [.changed, .changed, .unchanged])
        XCTAssertFalse(result.needsAttention)
    }

    func testJapaneseReport() throws {
        let result = try check("""
        A1: ボタン上の余白を32pxに変更しました。
        A2: 修正していません（文言の確認待ち）。
        A3: 触れていません。
        """)
        XCTAssertEqual(result.items.map(\.claim), [.changed, .unchanged, .unchanged])
        XCTAssertEqual(item("A2", in: result)?.issues, [.reportedNotDone])
    }

    // MARK: - Issues

    func testMissingSkippedAndProtectedChangedAreReported() throws {
        let result = try check("""
        A1: I did not change this; the design token is missing.
        A3: Changed the logo size to fit the new header.
        """)
        XCTAssertEqual(item("A1", in: result)?.issues, [.reportedNotDone])
        XCTAssertEqual(item("A2", in: result)?.claim, .missing)
        XCTAssertEqual(item("A2", in: result)?.issues, [.notReported])
        XCTAssertEqual(item("A3", in: result)?.issues, [.protectedAreaReportedChanged])
        XCTAssertEqual(result.summary, "2 of 3 items reported · 3 need attention")

        let message = try XCTUnwrap(result.followUpMessage())
        XCTAssertEqual(message, """
        Thanks for the report. Some items in the UI change contract need a follow-up:
        - A1: you reported leaving this unchanged. Apply it, or explain what blocks it.
        - A2: not reported. Tell me what you changed, or why you left it unchanged.
        - A3: this area must not change, but your report says it changed. Restore it to how it was.
        Keep A3 unchanged.
        Report back by ID again for the items above.
        """)
    }

    func testUnclearAndConflictingClaims() throws {
        let result = try check("""
        A1: see the screenshot.
        A2: changed the placeholder.
        Later I reverted A2, so A2 is unchanged now.
        A3: untouched.
        """)
        XCTAssertEqual(item("A1", in: result)?.claim, .unclear)
        XCTAssertEqual(item("A1", in: result)?.issues, [.claimUnclear])
        XCTAssertEqual(item("A2", in: result)?.claim, .conflicting)
        XCTAssertEqual(item("A2", in: result)?.evidence.map(\.line), [2, 3])
    }

    func testStrongNegationWithAChangeVerbIsUnclear() {
        XCTAssertEqual(AgentReportCheck.classify("A1: changed the color but did not change the size"), .unclear)
        XCTAssertEqual(AgentReportCheck.classify("A1: no change needed"), .unchanged)
        XCTAssertEqual(AgentReportCheck.classify("A1: Couldn't find the component."), .unchanged)
        XCTAssertEqual(AgentReportCheck.classify("A1: renamed the label"), .changed)
    }

    func testCodeSpansDoNotDriveTheClaim() {
        XCTAssertEqual(AgentReportCheck.classify("A1: set `isUnchanged = false` in `Header.tsx`"), .changed)
        XCTAssertEqual(AgentReportCheck.classify("A3: `changed` flag only, layout untouched"), .unchanged)
    }

    func testVerdictDisagreementIsFlaggedOnlyForClearClaims() throws {
        let project = signInProject(verdicts: [
            ConformanceVerdict(annotationID: "A1", verdict: .violated, changedPixelRatio: 0, source: .auto),
            ConformanceVerdict(annotationID: "A2", verdict: .unclear, changedPixelRatio: 0.1, source: .auto),
            ConformanceVerdict(annotationID: "A3", verdict: .violated, changedPixelRatio: 0.4, source: .auto),
        ])
        let result = try check("A1: moved the button.\nA2: updated.\nA3: untouched.", project)
        XCTAssertEqual(item("A1", in: result)?.verdict, .violated)
        XCTAssertEqual(item("A1", in: result)?.issues, [.verificationDisagreesChanged])
        XCTAssertEqual(item("A2", in: result)?.issues, [], "unclear verdicts are not evidence of a disagreement")
        XCTAssertEqual(item("A3", in: result)?.issues, [.verificationDisagreesUntouched])
    }

    func testVerdictsAreMatchedByDisplayLabelNotInternalID() throws {
        // 内部 ID A7 は表示ラベル A1（削除で繰り上がった後）。
        var project = ProjectDocument.empty()
        project.annotations = [annotation("A7")]
        project.verdicts = [ConformanceVerdict(annotationID: "A7", verdict: .violated, changedPixelRatio: 0, source: .auto)]
        let result = try check("A1: changed the spacing.", project)
        XCTAssertEqual(result.items.map(\.label), ["A1"])
        XCTAssertEqual(result.items.first?.issues, [.verificationDisagreesChanged])
    }

    // MARK: - Stray references

    func testUnknownAndOutOfContractIDs() throws {
        var project = signInProject()
        project.annotations.append(annotation("A4", status: .ignored))
        let result = try check("""
        A1: changed. A2: changed. A3: untouched.
        A4: also tightened the footer.
        A9: fixed.
        """, project)
        XCTAssertEqual(result.strayReferences.map(\.label), ["A4", "A9"])
        XCTAssertEqual(result.strayReferences.map(\.kind), [.notInContract, .unknown])
        XCTAssertTrue(result.needsAttention)
        let message = try XCTUnwrap(result.followUpMessage())
        XCTAssertTrue(message.contains("- A4: this item was not part of the requested changes. Revert any change you made for it."))
        XCTAssertTrue(message.contains("- A9: this ID is not in the contract."))
    }

    // MARK: - ID recognition

    func testReferencedLabels() {
        XCTAssertEqual(AgentReportCheck.referencedLabels(in: "A1, A2 and C1: done"), ["A1", "A2", "C1"])
        XCTAssertEqual(AgentReportCheck.referencedLabels(in: "A2–A4: updated"), ["A2", "A3", "A4"])
        XCTAssertEqual(AgentReportCheck.referencedLabels(in: "A1 to A3 done"), ["A1", "A2", "A3"])
        XCTAssertEqual(AgentReportCheck.referencedLabels(in: "**A3**: untouched (`A3`)"), ["A3"])
        XCTAssertEqual(AgentReportCheck.referencedLabels(in: "color #A1B2C3, a11y, A1x, BA1, A01, A12345"), [])
        XCTAssertEqual(AgentReportCheck.referencedLabels(in: "A10: ok, A1: ok"), ["A10", "A1"])
        // 逆順・接頭辞の違う範囲は両端だけ。
        XCTAssertEqual(AgentReportCheck.referencedLabels(in: "A3-A1"), ["A3", "A1"])
        XCTAssertEqual(AgentReportCheck.referencedLabels(in: "A1-C3"), ["A1", "C3"])
    }

    func testOneLineCanReportSeveralItems() throws {
        let result = try check("A1, A2: implemented.\nA3: untouched.")
        XCTAssertEqual(result.items.map(\.claim), [.changed, .changed, .unchanged])
    }

    // MARK: - Input errors

    func testEmptyTooLargeAndNothingToReport() {
        XCTAssertThrowsError(try check("  \n ")) { XCTAssertEqual($0 as? AgentReportCheck.CheckError, .emptyReport) }
        let huge = String(repeating: "a", count: AgentReportCheck.maximumReportBytes + 1)
        XCTAssertThrowsError(try check(huge)) {
            XCTAssertEqual($0 as? AgentReportCheck.CheckError, .reportTooLarge(bytes: AgentReportCheck.maximumReportBytes + 1))
        }
        var empty = ProjectDocument.empty()
        empty.annotations = [annotation("A1", status: .candidate)]
        XCTAssertThrowsError(try check("A1: done", empty)) {
            XCTAssertEqual($0 as? AgentReportCheck.CheckError, .nothingToReport)
        }
    }

    func testEvidenceIsClippedAndBounded() throws {
        let long = "A1: changed " + String(repeating: "x", count: 500)
        let report = Array(repeating: long, count: 8).joined(separator: "\n") + "\nA2: changed\nA3: untouched"
        let result = try check(report)
        let evidence = try XCTUnwrap(item("A1", in: result)?.evidence)
        XCTAssertEqual(evidence.count, AgentReportCheck.maximumEvidencePerItem)
        XCTAssertEqual(evidence[0].text.unicodeScalars.count, AgentReportCheck.maximumEvidenceLength + 1)
        XCTAssertTrue(evidence[0].text.hasSuffix("…"))
    }

    func testCRLFLinesAreNumberedLikeLF() throws {
        let result = try check("intro\r\nA1: changed\r\nA2: changed\r\nA3: untouched")
        XCTAssertEqual(item("A3", in: result)?.evidence.first?.line, 4)
        XCTAssertEqual(result.lineCount, 4)
    }

    func testCheckIsDeterministic() throws {
        let report = "A1: changed\nA9: fixed\nA3: changed"
        XCTAssertEqual(try check(report), try check(report))
    }

    // MARK: - CLI layer

    func testParseArguments() {
        XCTAssertEqual(try AgentReportCLI.parseArguments(["--report", "-", "--project", "p.patchlens"]).get(),
                       AgentReportCLIOptions(projectPath: "p.patchlens", reportPath: "-", format: .text))
        XCTAssertEqual(try AgentReportCLI.parseArguments(["--project", "p", "--report", "r.md", "--format", "json"]).get().format, .json)
        func failure(_ args: [String]) -> String? {
            if case .failure(let error) = AgentReportCLI.parseArguments(args) { return error.message }
            return nil
        }
        XCTAssertEqual(failure(["--project", "p"]), "missing required --report <reply.md|->")
        XCTAssertEqual(failure(["--report", "r"]), "missing required --project <path.patchlens>")
        XCTAssertEqual(failure(["--project", "p", "--project", "q", "--report", "r"]), "--project specified more than once")
        XCTAssertEqual(failure(["--project", "--report", "r"]), "--project requires a value")
        XCTAssertEqual(failure(["--project", "-", "--report", "r"]), "--project requires a value")
        XCTAssertEqual(failure(["--project", "p", "--report", "r", "--format", "xml"]), "--format must be text or json")
        XCTAssertEqual(failure(["--verbose"]), "unrecognized argument: --verbose")
        XCTAssertEqual(failure(["--project"]), "--project requires a value")
    }

    func testRunProducesJSONContractAndExitCode() throws {
        let project = signInProject()
        let options = AgentReportCLIOptions(projectPath: "/x.patchlens", reportPath: "-", format: .json)
        let run = try AgentReportCLI.run(options: options, loadProject: { _ in project },
                                         standardInput: { Data("A1: changed\nA3: changed".utf8) })
        XCTAssertEqual(run.exitCode, .needsAttention)
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(run.output.utf8)) as? [String: Any])
        XCTAssertEqual(object["contractVersion"] as? String, "1.0")
        XCTAssertEqual(object["kind"] as? String, "patchlens-agent-report-check")
        let summary = try XCTUnwrap(object["summary"] as? [String: Int])
        XCTAssertEqual(summary, ["items": 3, "reported": 2, "needsAttention": 2, "strayReferences": 0])
        let items = try XCTUnwrap(object["items"] as? [[String: Any]])
        XCTAssertEqual(items.map { $0["id"] as? String }, ["A1", "A2", "A3"])
        XCTAssertEqual(items[2]["issues"] as? [String], ["protectedAreaReportedChanged"])
        XCTAssertTrue(items[0]["verdict"] == nil, "no verdict key without a conformance pass")
        XCTAssertNotNil(object["followUp"] as? String)

        let clean = try AgentReportCLI.run(options: options, loadProject: { _ in project },
                                           standardInput: { Data("A1: changed\nA2: changed\nA3: untouched".utf8) })
        XCTAssertEqual(clean.exitCode, .clean)
        XCTAssertTrue(clean.output.contains("\"followUp\":null"))
    }

    func testRunTextOutput() throws {
        let options = AgentReportCLIOptions(projectPath: "/x.patchlens", reportPath: "-", format: .text)
        let run = try AgentReportCLI.run(options: options, loadProject: { _ in self.signInProject() },
                                         standardInput: { Data("A1: changed\nA9: fixed".utf8) })
        XCTAssertEqual(run.output.components(separatedBy: "\n").prefix(5), [
            "1 of 3 items reported · 2 need attention · 1 reference outside the contract",
            "",
            "  A1 [Change] Reported changed (line 1)",
            "! A2 [Change] Not reported",
            "! A3 [Do Not Change] Not reported",
        ])
        XCTAssertTrue(run.output.contains("! A9 — no such ID in the project (line 2)"))
    }

    func testRunRejectsInvalidInput() {
        let options = AgentReportCLIOptions(projectPath: "/x.patchlens", reportPath: "-", format: .text)
        XCTAssertThrowsError(try AgentReportCLI.run(options: options, loadProject: { _ in self.signInProject() },
                                                    standardInput: { Data([0xFF, 0xFE]) })) {
            XCTAssertEqual(($0 as? AgentReportCLIError)?.message, "the report is not valid UTF-8: -")
        }
        XCTAssertThrowsError(try AgentReportCLI.run(options: options, loadProject: { _ in throw CocoaError(.fileNoSuchFile) },
                                                    standardInput: { Data() })) {
            XCTAssertTrue(($0 as? AgentReportCLIError)?.message.hasPrefix("Failed to load project: /x.patchlens") == true)
        }
        let missing = AgentReportCLIOptions(projectPath: "/x.patchlens", reportPath: "/nonexistent/report.md", format: .text)
        XCTAssertThrowsError(try AgentReportCLI.run(options: missing, loadProject: { _ in self.signInProject() })) {
            XCTAssertEqual(($0 as? AgentReportCLIError)?.message, "cannot read report: /nonexistent/report.md")
        }
    }

    func testReadReportFromFileStopsAtTheLimit() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = directory.appendingPathComponent("report.md")
        try Data(repeating: 0x61, count: AgentReportCheck.maximumReportBytes + 10).write(to: file)
        XCTAssertThrowsError(try AgentReportCLI.readReport(path: file.path)) {
            XCTAssertEqual(($0 as? AgentReportCLIError)?.message,
                           AgentReportCheck.CheckError.reportTooLarge(bytes: AgentReportCheck.maximumReportBytes + 1).message)
        }
        try Data("A1: changed".utf8).write(to: file)
        XCTAssertEqual(try AgentReportCLI.readReport(path: file.path), "A1: changed")
    }

    /// 開けても読めないパス（ディレクトリ）は、空の報告として扱わず、読めないことを伝える。
    /// 空の報告として扱うと「返答を貼ってください」という誤った案内になり、原因が利用者に届かない。
    func testReadReportFailureIsNotReportedAsAnEmptyReport() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        XCTAssertThrowsError(try AgentReportCLI.readReport(path: directory.path)) {
            XCTAssertEqual(($0 as? AgentReportCLIError)?.message, "cannot read report: \(directory.path)")
        }
        // 空のファイルは従来どおり読めて、照合で「空」として拒否される。
        let empty = directory.appendingPathComponent("empty.md")
        try Data().write(to: empty)
        XCTAssertEqual(try AgentReportCLI.readReport(path: empty.path), "")
    }
}
