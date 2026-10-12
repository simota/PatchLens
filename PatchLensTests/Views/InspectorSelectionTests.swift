import AppKit
import SwiftUI
import XCTest
@testable import PatchLens

final class InspectorSelectionTests: XCTestCase {
    @MainActor
    func testSelectingMaskClearsAnnotationAndCorrespondenceSelections() {
        let viewModel = ProjectViewModel()
        viewModel.selectedAnnotationIDs = ["A1", "A2"]
        viewModel.selectedAnnotationID = "A1"

        viewModel.selectedRedactionID = "M1"

        XCTAssertNil(viewModel.selectedAnnotationID)
        XCTAssertTrue(viewModel.selectedAnnotationIDs.isEmpty)
        XCTAssertEqual(viewModel.selectedRedactionID, "M1")

        viewModel.selectedCorrespondenceID = "C1"
        XCTAssertNil(viewModel.selectedRedactionID)

        viewModel.selectedRedactionID = "M2"
        XCTAssertNil(viewModel.selectedCorrespondenceID)
        XCTAssertEqual(viewModel.selectedRedactionID, "M2")
    }

    @MainActor
    func testSelectingAnnotationClearsOtherKindsAndPreservesAnnotationMultiselection() {
        let viewModel = ProjectViewModel()
        viewModel.selectedRedactionID = "M1"
        viewModel.selectedAnnotationID = "A1"
        XCTAssertNil(viewModel.selectedRedactionID)

        viewModel.selectedCorrespondenceID = "C1"
        XCTAssertNil(viewModel.selectedAnnotationID)
        XCTAssertTrue(viewModel.selectedAnnotationIDs.isEmpty)

        viewModel.selectedAnnotationIDs = ["A1", "A2"]
        viewModel.selectedAnnotationID = "A2"

        XCTAssertNil(viewModel.selectedCorrespondenceID)
        XCTAssertEqual(viewModel.selectedAnnotationIDs, ["A1", "A2"])
        XCTAssertEqual(viewModel.selectedAnnotationID, "A2")
    }

    @MainActor
    func testClearingInactiveSelectionDoesNotDismissCurrentInspectorTarget() {
        let viewModel = ProjectViewModel()
        viewModel.selectedRedactionID = "M1"
        viewModel.selectedAnnotationID = nil
        viewModel.selectedCorrespondenceID = nil
        XCTAssertEqual(viewModel.selectedRedactionID, "M1")

        viewModel.selectedCorrespondenceID = "C1"
        viewModel.selectedRedactionID = nil
        XCTAssertEqual(viewModel.selectedCorrespondenceID, "C1")

        viewModel.selectedAnnotationID = "A1"
        viewModel.selectedRedactionID = nil
        viewModel.selectedCorrespondenceID = nil
        XCTAssertEqual(viewModel.selectedAnnotationID, "A1")
        XCTAssertEqual(viewModel.selectedAnnotationIDs, ["A1"])
    }

    @MainActor
    func testChangingSelectionWhileEditingKeepsInstructionsSeparate() throws {
        let viewModel = ProjectViewModel()
        let first = try XCTUnwrap(viewModel.addRectangleAnnotation(
            from: .zero, to: CGPoint(x: 40, y: 40), mapper: CoordinateMapper()
        ))
        let second = try XCTUnwrap(viewModel.addRectangleAnnotation(
            from: CGPoint(x: 60, y: 60), to: CGPoint(x: 100, y: 100), mapper: CoordinateMapper()
        ))
        viewModel.updateInstruction("First instruction", for: first.id)
        viewModel.updateInstruction("Second instruction", for: second.id)
        viewModel.selectedAnnotationID = first.id

        let host = NSHostingView(rootView: InspectorView().environmentObject(viewModel))
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 400, height: 900),
            styleMask: [.titled, .closable], backing: .buffered, defer: false
        )
        window.isReleasedWhenClosed = false
        window.contentView = host
        window.makeKeyAndOrderFront(nil)
        defer { window.close() }

        XCTAssertTrue(waitUntil { self.instructionEditor(in: host)?.string == "First instruction" })
        let firstEditor = try XCTUnwrap(instructionEditor(in: host))
        XCTAssertTrue(window.makeFirstResponder(firstEditor))
        // Let SwiftUI receive the native focus change before replacing the selection.
        RunLoop.current.run(until: Date().addingTimeInterval(0.1))

        viewModel.selectedAnnotationID = second.id

        XCTAssertTrue(waitUntil { self.instructionEditor(in: host)?.string == "Second instruction" })
        let secondEditor = try XCTUnwrap(instructionEditor(in: host))
        XCTAssertTrue(window.makeFirstResponder(secondEditor))
        secondEditor.setSelectedRange(NSRange(location: secondEditor.string.utf16.count, length: 0))
        secondEditor.insertText(" updated", replacementRange: secondEditor.selectedRange())

        XCTAssertTrue(waitUntil {
            viewModel.project.annotations.first(where: { $0.id == second.id })?.instruction == "Second instruction updated"
        })
        XCTAssertEqual(
            viewModel.project.annotations.first(where: { $0.id == first.id })?.instruction,
            "First instruction"
        )
    }

    @MainActor
    private func instructionEditor(in view: NSView) -> NSTextView? {
        if let textView = view as? NSTextView, textView.isEditable { return textView }
        for child in view.subviews {
            if let editor = instructionEditor(in: child) { return editor }
        }
        return nil
    }

    @MainActor
    private func waitUntil(_ condition: () -> Bool) -> Bool {
        let deadline = Date().addingTimeInterval(3)
        while !condition(), Date() < deadline {
            RunLoop.current.run(until: Date().addingTimeInterval(0.01))
        }
        return condition()
    }
}
