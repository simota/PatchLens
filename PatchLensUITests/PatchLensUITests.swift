import AppKit
import XCTest

final class PatchLensUITests: XCTestCase {
    override func setUpWithError() throws {
        continueAfterFailure = false
    }

    @MainActor
    func testAppLaunches() throws {
        let app = XCUIApplication()
        app.launchArguments = mainScreenWindowArguments
        app.launch()
        XCTAssertTrue(app.windows.firstMatch.waitForExistence(timeout: 5))
        moveToMainScreen(window: app.windows.firstMatch)
        attachScreenshot(of: app.windows.firstMatch, named: "Launch — empty editor")
        app.terminate()
    }

    /// Exercises the production Inspector / Changes split at a laptop-sized window.
    @MainActor
    func testCompactEditorKeepsInspectorAndChangesUsable() throws {
        let app = launchApp(runID: UUID().uuidString)
        defer { app.terminate() }
        let window = app.windows.firstMatch
        XCTAssertTrue(window.waitForExistence(timeout: 10))
        resize(window: window, to: CGSize(width: 1100, height: 760))

        let instruction = app.descendants(matching: .any)["annotation-instruction-editor"]
        XCTAssertTrue(instruction.waitForExistence(timeout: 5))
        makeHittable(instruction, in: app)
        assertVisible(instruction, in: window)
        let change = app.descendants(matching: .any)["change-row-A1"]
        XCTAssertTrue(change.waitForExistence(timeout: 5))
        assertVisible(change, in: window)

        for identifier in ["preview-button", "export-button", "zoom-in-button", "zoom-out-button", "zoom-reset-button"] {
            assertVisible(app.buttons[identifier], in: window)
        }

        instruction.click()
        instruction.typeKey("a", modifierFlags: .command)
        instruction.typeText("A compact window still supports editing this change.")
        // Selecting the Changes row must keep the same instruction and its canvas selection.
        change.click()
        XCTAssertEqual(instruction.value as? String, "A compact window still supports editing this change.")
        XCTAssertTrue(app.descendants(matching: .any)["annotation-resize-bottom-right"].exists)
        attachScreenshot(of: window, named: "Compact editor — instruction and Changes")

        let reset = app.buttons["zoom-reset-button"]
        app.typeKey("0", modifierFlags: .command)
        XCTAssertTrue(waitForValue("100 percent", on: reset))
        app.typeKey("=", modifierFlags: .command)
        let zoomChanged = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "value != %@", "100 percent"),
            object: reset
        )
        XCTAssertEqual(XCTWaiter.wait(for: [zoomChanged], timeout: 5), .completed)
        app.typeKey("0", modifierFlags: .command)
        XCTAssertTrue(waitForValue("100 percent", on: reset))
    }

    @MainActor
    func testCompactPreflightCanBeReviewedAndDismissedWithKeyboard() throws {
        let app = launchApp(runID: UUID().uuidString)
        defer { app.terminate() }
        let window = app.windows.firstMatch
        XCTAssertTrue(window.waitForExistence(timeout: 10))
        resize(window: window, to: CGSize(width: 1100, height: 760))

        let previewButton = app.buttons["preview-button"]
        assertVisible(previewButton, in: window)
        previewButton.click()

        let done = app.buttons["preflight-done-button"]
        XCTAssertTrue(done.waitForExistence(timeout: 10))
        XCTAssertTrue(done.isHittable)
        let preview = app.images["preflight-preview-image"]
        XCTAssertTrue(preview.waitForExistence(timeout: 20), "Synthetic fixture must render a real final PNG")
        XCTAssertTrue(app.descendants(matching: .any)["preflight-readiness"].exists)
        let partition = app.descendants(matching: .any)["preflight-output-partition"]
        XCTAssertTrue(partition.exists)
        let segments = partition.descendants(matching: .radioButton).allElementsBoundByIndex
        XCTAssertEqual(segments.count, 3, partition.debugDescription)
        XCTAssertTrue(segments.allSatisfy(\.isHittable), partition.debugDescription)
        attachScreenshot(of: window, named: "Compact Visual Preflight — rendered output")

        app.typeKey(XCUIKeyboardKey.escape.rawValue, modifierFlags: [])
        let dismissed = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "exists == false"),
            object: done
        )
        XCTAssertEqual(XCTWaiter.wait(for: [dismissed], timeout: 5), .completed)
        assertVisible(previewButton, in: window)
    }

    /// @critical MVP journey: fixture load → resize → instruction edit → export → save → relaunch.
    @MainActor
    func testCriticalMVPJourneyPersistsAndExportsMatchingAnnotation() throws {
        let runID = UUID().uuidString
        let app = launchApp(runID: runID)

        let window = app.windows.firstMatch
        XCTAssertTrue(window.waitForExistence(timeout: 10))
        maximize(window: window)
        let artifactRoot = try artifactRoot(advertisedBy: app, runID: runID)

        let handle = app.descendants(matching: .any)["annotation-resize-bottom-right"]
        XCTAssertTrue(handle.waitForExistence(timeout: 5))
        let handleStart = handle.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        let handleEnd = handle.coordinate(withNormalizedOffset: CGVector(dx: 2.0, dy: 2.0))
        handleStart.press(forDuration: 0.1, thenDragTo: handleEnd)

        let instruction = app.descendants(matching: .any)["annotation-instruction-editor"]
        XCTAssertTrue(instruction.waitForExistence(timeout: 5))
        makeHittable(instruction, in: app)
        XCTAssertTrue(instruction.isHittable)
        instruction.click()
        instruction.typeKey("a", modifierFlags: .command)
        instruction.typeText("Expand the highlighted card to fit the content")
        attachScreenshot(of: window, named: "MVP journey — resized and edited annotation")

        let exportButton = app.buttons["export-button"]
        XCTAssertTrue(exportButton.waitForExistence(timeout: 5))
        exportButton.click()
        XCTAssertTrue(app.staticTexts["ui-test-export-complete"].waitForExistence(timeout: 20))

        let exported = try assertExport(artifactRoot: artifactRoot)
        XCTAssertTrue(FileManager.default.fileExists(atPath: exported.folder.appendingPathComponent("annotated.png").path))

        app.typeKey("s", modifierFlags: .command)
        XCTAssertTrue(waitForProjectJSON(
            artifactRoot: artifactRoot,
            instruction: "Expand the highlighted card to fit the content",
            width: exported.width,
            height: exported.height
        ))
        app.terminate()

        let relaunched = launchApp(runID: runID)
        let relaunchedWindow = relaunched.windows.firstMatch
        XCTAssertTrue(relaunchedWindow.waitForExistence(timeout: 10))
        maximize(window: relaunchedWindow)
        let restoredHandle = relaunched.descendants(matching: .any)["annotation-resize-bottom-right"]
        XCTAssertTrue(restoredHandle.waitForExistence(timeout: 10))
        let restoredInstruction = relaunched.descendants(matching: .any)["annotation-instruction-editor"]
        XCTAssertTrue(restoredInstruction.waitForExistence(timeout: 5))
        XCTAssertEqual(restoredInstruction.value as? String, "Expand the highlighted card to fit the content")
        relaunched.terminate()
    }

    /// The real Output control must persist the sharing choice and drive the exported files.
    @MainActor
    func testSourceImagesToggleSupportsKeyboardSaveReopenAndExport() throws {
        let runID = UUID().uuidString
        let app = launchApp(runID: runID)
        defer { app.terminate() }
        let window = app.windows.firstMatch
        XCTAssertTrue(window.waitForExistence(timeout: 10))
        maximize(window: window)
        let artifactRoot = try artifactRoot(advertisedBy: app, runID: runID)
        let originalURL = artifactRoot.appendingPathComponent("fixture.png")
        let originalBytes = try Data(contentsOf: originalURL)

        let toggle = sourceImagesToggle(in: app)
        XCTAssertTrue(waitForValue("0", on: toggle), "The saved UI-test fixture starts with source copies disabled")
        XCTAssertEqual(toggle.label, "Include source images")
        toggle.click()
        XCTAssertTrue(waitForValue("1", on: toggle))
        focusWithTab(toggle, in: app)
        app.typeKey(" ", modifierFlags: [])
        XCTAssertTrue(waitForValue("0", on: toggle))
        app.typeKey(" ", modifierFlags: [])
        XCTAssertTrue(waitForValue("1", on: toggle))
        attachScreenshot(of: window, named: "Output — source images enabled")

        app.typeKey("s", modifierFlags: .command)
        XCTAssertTrue(waitForSourceImagesSetting(artifactRoot: artifactRoot, enabled: true))
        app.terminate()

        let relaunched = launchApp(runID: runID)
        defer { relaunched.terminate() }
        let relaunchedWindow = relaunched.windows.firstMatch
        XCTAssertTrue(relaunchedWindow.waitForExistence(timeout: 10))
        maximize(window: relaunchedWindow)
        XCTAssertTrue(waitForValue("1", on: sourceImagesToggle(in: relaunched)),
                      "Reopening the saved project must restore the sharing choice")
        let exportButton = relaunched.buttons["export-button"]
        assertVisible(exportButton, in: relaunchedWindow)
        exportButton.click()
        XCTAssertTrue(relaunched.staticTexts["ui-test-export-complete"].waitForExistence(timeout: 20))

        let folders = try FileManager.default.contentsOfDirectory(
            at: artifactRoot.appendingPathComponent("Exports", isDirectory: true),
            includingPropertiesForKeys: [.isDirectoryKey],
            options: [.skipsHiddenFiles]
        ).filter { (try? $0.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true }
        XCTAssertEqual(folders.count, 1)
        let folder = try XCTUnwrap(folders.first)
        for name in ["annotated.png", "annotations.json", "instructions.md", "manifest.json", "README.md"] {
            XCTAssertTrue(FileManager.default.fileExists(atPath: folder.appendingPathComponent(name).path),
                          "Changing source-image sharing must preserve \(name)")
        }
        let copy = try Data(contentsOf: folder.appendingPathComponent("source-images/source.png"))
        XCTAssertEqual(Array(copy.prefix(8)), [137, 80, 78, 71, 13, 10, 26, 10], "The source copy must be a real PNG")
        let manifestData = try Data(contentsOf: folder.appendingPathComponent("manifest.json"))
        let manifest = try XCTUnwrap(JSONSerialization.jsonObject(with: manifestData) as? [String: Any])
        let files = try XCTUnwrap(manifest["files"] as? [[String: Any]])
        XCTAssertTrue(files.contains { $0["name"] as? String == "source-images/" })
        let readme = try String(contentsOf: folder.appendingPathComponent("README.md"), encoding: .utf8)
        XCTAssertTrue(readme.contains("`source-images/`"))
        XCTAssertEqual(try Data(contentsOf: originalURL), originalBytes, "Sharing a copy must preserve the original")
    }

    @MainActor
    private func sourceImagesToggle(in app: XCUIApplication) -> XCUIElement {
        let toggle = app.descendants(matching: .any).matching(NSPredicate(
            format: "identifier == %@ AND elementType IN %@", "include-source-images-toggle",
            [XCUIElement.ElementType.checkBox.rawValue, XCUIElement.ElementType.switch.rawValue]
        )).firstMatch
        if !toggle.exists {
            let output = app.disclosureTriangles.matching(NSPredicate(format: "label BEGINSWITH %@", "Output")).firstMatch
            XCTAssertTrue(output.waitForExistence(timeout: 5))
            makeHittable(output, in: app)
            XCTAssertTrue(output.isHittable)
            let chevronInset = 26.0
            output.coordinate(withNormalizedOffset: CGVector(dx: 0, dy: 0.5))
                .withOffset(CGVector(dx: chevronInset, dy: 0))
                .click()
        }
        XCTAssertTrue(toggle.waitForExistence(timeout: 5))
        makeHittable(toggle, in: app)
        assertVisible(toggle, in: app.windows.firstMatch)
        return toggle
    }

    @MainActor
    private func focusWithTab(_ element: XCUIElement, in app: XCUIApplication) {
        func isFocused() -> Bool { element.value(forKey: "hasKeyboardFocus") as? Bool == true }
        XCTAssertTrue(NSApplication.shared.isFullKeyboardAccessEnabled,
                      "Turn on System Settings > Keyboard > Keyboard navigation; Tab skips buttons and switches without it")
        let inspectorStart = app.descendants(matching: .any)["annotation-instruction-editor"]
        makeHittable(inspectorStart, in: app)
        inspectorStart.click()
        for _ in 0..<80 where !isFocused() {
            app.typeKey(.tab, modifierFlags: .control)
        }
        XCTAssertTrue(isFocused(), "\(element.identifier) must be reachable from the instruction with Control-Tab")
    }

    private func waitForSourceImagesSetting(artifactRoot: URL, enabled: Bool) -> Bool {
        let url = artifactRoot
            .appendingPathComponent("MVP.patchlens", isDirectory: true)
            .appendingPathComponent("project.json")
        let predicate = NSPredicate { _, _ in
            guard let data = try? Data(contentsOf: url),
                  let payload = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let config = payload["exportConfig"] as? [String: Any]
            else { return false }
            return config["includeSourceImages"] as? Bool == enabled
        }
        let expectation = XCTNSPredicateExpectation(predicate: predicate, object: nil)
        return XCTWaiter.wait(for: [expectation], timeout: 5) == .completed
    }

    @MainActor
    private var mainScreenWindowArguments: [String] {
        guard let screen = NSScreen.screens.first?.frame else { return [] }
        return ["-NSWindow Frame main", "40 100 1200 800 0 0 \(Int(screen.width)) \(Int(screen.height)) "]
    }

    @MainActor
    private func launchApp(runID: String) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = [
            "--patchlens-ui-test",
            "--patchlens-ui-test-run-id", runID
        ] + mainScreenWindowArguments
        app.launch()
        if app.windows.firstMatch.waitForExistence(timeout: 10) {
            moveToMainScreen(window: app.windows.firstMatch)
        }
        return app
    }

    @MainActor
    private func moveToMainScreen(window: XCUIElement) {
        guard let screen = NSScreen.screens.first else { return }
        let area = CGRect(x: screen.visibleFrame.minX, y: screen.frame.maxY - screen.visibleFrame.maxY,
                          width: screen.visibleFrame.width, height: screen.visibleFrame.height)
        let frame = window.frame
        guard !area.contains(frame) else { return }
        let grip = window.coordinate(withNormalizedOffset: .zero)
            .withOffset(CGVector(dx: frame.width * 0.75, dy: 12))
        grip.press(forDuration: 0.1, thenDragTo: grip.withOffset(
            CGVector(dx: area.minX + 20 - frame.minX, dy: area.minY + 20 - frame.minY)))
        let moved = XCTNSPredicateExpectation(
            predicate: NSPredicate { _, _ in area.contains(window.frame) }, object: nil
        )
        XCTAssertEqual(XCTWaiter.wait(for: [moved], timeout: 5), .completed,
                       "Dragging and screenshots need the whole window on the main screen")
    }

    @MainActor
    private func maximize(window: XCUIElement) {
        let button = window.buttons["_XCUI:FullScreenWindow"]
        guard button.exists else { return }
        let originalHeight = window.frame.height
        button.click()
        let expectation = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "frame.size.height > %f", originalHeight),
            object: window
        )
        _ = XCTWaiter.wait(for: [expectation], timeout: 5)
    }

    @MainActor
    private func resize(window: XCUIElement, to size: CGSize) {
        let origin = window.coordinate(withNormalizedOffset: .zero)
        let corner = origin.withOffset(CGVector(dx: window.frame.width - 2, dy: window.frame.height - 2))
        let target = origin.withOffset(CGVector(dx: size.width - 2, dy: size.height - 2))
        corner.press(forDuration: 0.1, thenDragTo: target)
        let resized = XCTNSPredicateExpectation(
            predicate: NSPredicate { _, _ in
                abs(window.frame.width - size.width) < 40 && abs(window.frame.height - size.height) < 40
            },
            object: nil
        )
        XCTAssertEqual(XCTWaiter.wait(for: [resized], timeout: 5), .completed,
                       "The regression must run in a constrained window, not silently keep a large window")
    }

    @MainActor
    private func assertVisible(_ element: XCUIElement, in window: XCUIElement,
                               file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertTrue(element.waitForExistence(timeout: 5), file: file, line: line)
        XCTAssertTrue(element.isHittable, "\(element.identifier) must be reachable", file: file, line: line)
        XCTAssertTrue(window.frame.insetBy(dx: -1, dy: -1).contains(element.frame),
                      "\(element.identifier) must fit inside the window", file: file, line: line)
    }

    @MainActor
    private func waitForValue(_ value: String, on element: XCUIElement) -> Bool {
        let expectation = XCTNSPredicateExpectation(
            predicate: NSPredicate { _, _ in element.value.map { "\($0)" } == value }, object: nil
        )
        return XCTWaiter.wait(for: [expectation], timeout: 5) == .completed
    }

    @MainActor
    private func attachScreenshot(of element: XCUIElement, named name: String) {
        let attachment = XCTAttachment(screenshot: element.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    @MainActor
    private func makeHittable(_ element: XCUIElement, in app: XCUIApplication) {
        guard !element.isHittable else { return }
        let point = CGPoint(x: element.frame.midX, y: element.frame.midY)
        let containers = app.scrollViews.allElementsBoundByIndex
            .filter { candidate in
                candidate.identifier != element.identifier
                    && candidate.frame.contains(point)
                    && candidate.frame.height > element.frame.height + 20
            }
            .sorted { $0.frame.height < $1.frame.height }
        guard let container = containers.first else { return }

        for delta in [-120.0, 120.0, -240.0, 240.0] where !element.isHittable {
            container.scroll(byDeltaX: 0, deltaY: delta)
        }
    }

    private func assertExport(artifactRoot: URL) throws -> (folder: URL, width: Double, height: Double) {
        let exports = artifactRoot.appendingPathComponent("Exports", isDirectory: true)
        let folders = try FileManager.default.contentsOfDirectory(
            at: exports,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: [.skipsHiddenFiles]
        ).filter { (try? $0.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true }
        let folder = try XCTUnwrap(folders.first)
        let markdown = try String(contentsOf: folder.appendingPathComponent("instructions.md"), encoding: .utf8)
        let data = try Data(contentsOf: folder.appendingPathComponent("annotations.json"))
        let payload = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        let annotations = try XCTUnwrap(payload["annotations"] as? [[String: Any]])
        let annotation = try XCTUnwrap(annotations.first)
        XCTAssertEqual(annotation["id"] as? String, "A1")
        XCTAssertEqual(annotation["instruction"] as? String, "Expand the highlighted card to fit the content")
        let rect = try XCTUnwrap(annotation["rect"] as? [String: Any])
        let width = try XCTUnwrap(rect["width"] as? Double)
        let height = try XCTUnwrap(rect["height"] as? Double)
        XCTAssertGreaterThan(width, 220)
        XCTAssertGreaterThan(height, 140)
        XCTAssertTrue(markdown.contains("A1"))
        XCTAssertTrue(markdown.contains("Expand the highlighted card to fit the content"))
        return (folder, width, height)
    }

    private func waitForProjectJSON(artifactRoot: URL, instruction: String, width: Double, height: Double) -> Bool {
        let url = artifactRoot
            .appendingPathComponent("MVP.patchlens", isDirectory: true)
            .appendingPathComponent("project.json")
        let predicate = NSPredicate { _, _ in
            guard let data = try? Data(contentsOf: url),
                  let payload = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let annotations = payload["annotations"] as? [[String: Any]]
            else { return false }
            guard let annotation = annotations.first,
                  annotation["instruction"] as? String == instruction,
                  let rect = annotation["targetRect"] as? [String: Any],
                  let savedWidth = rect["width"] as? Double,
                  let savedHeight = rect["height"] as? Double
            else { return false }
            return abs(savedWidth - width) < 0.01 && abs(savedHeight - height) < 0.01
        }
        let expectation = XCTNSPredicateExpectation(predicate: predicate, object: nil)
        return XCTWaiter.wait(for: [expectation], timeout: 5) == .completed
    }

    @MainActor
    private func artifactRoot(advertisedBy app: XCUIApplication, runID: String) throws -> URL {
        let prefix = "ui-test-artifact-root|"
        let element = app.staticTexts
            .matching(NSPredicate(format: "identifier BEGINSWITH %@", prefix))
            .firstMatch
        XCTAssertTrue(element.waitForExistence(timeout: 10))
        let path = String(element.identifier.dropFirst(prefix.count))
        XCTAssertFalse(path.isEmpty)
        XCTAssertTrue(path.hasSuffix("/PatchLensUITests/\(runID)"))
        return URL(fileURLWithPath: path, isDirectory: true)
    }
}
