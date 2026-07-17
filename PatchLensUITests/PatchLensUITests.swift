import XCTest

final class PatchLensUITests: XCTestCase {
    @MainActor
    func testAppLaunches() throws {
        let app = XCUIApplication()
        app.launch()
        XCTAssertTrue(app.windows.firstMatch.waitForExistence(timeout: 5))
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

    @MainActor
    private func launchApp(runID: String) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = [
            "--patchlens-ui-test",
            "--patchlens-ui-test-run-id", runID
        ]
        app.launch()
        return app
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
