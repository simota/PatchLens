import XCTest
@testable import PatchLens

/// 構造化項目からの指示文の下書き（docs/spec/07「指示文の下書き」）。
final class InstructionDraftTests: XCTestCase {

    private func annotation(
        _ type: AnnotationType,
        instruction: String = "",
        before: String? = nil,
        after: String? = nil,
        doNotChange: Bool = false,
        visibleText: [String]? = nil,
        numericDelta: NumericDelta? = nil,
        moveDelta: MoveDelta? = nil,
        anchor: DestinationAnchor? = nil,
        behavior: BehaviorSpec? = nil
    ) -> Annotation {
        Annotation(
            id: "A1", type: type, mode: .single,
            targetRect: RectValue(x: 10, y: 10, width: 40, height: 20),
            beforeRect: nil, afterRect: nil, callout: nil,
            instruction: instruction, before: before, after: after, priority: .medium,
            classification: nil, doNotChange: doNotChange, tags: [], status: .candidate,
            destinationAnchor: anchor, moveDelta: moveDelta, numericDelta: numericDelta,
            behaviorSpec: behavior, visibleText: visibleText)
    }

    func testDoNotChangeNamesVisibleTextOrArea() {
        XCTAssertEqual(InstructionDraft.draft(for: annotation(.constraint, doNotChange: true)),
                       "Keep this area unchanged.")
        XCTAssertEqual(InstructionDraft.draft(for: annotation(.layout, doNotChange: true, visibleText: ["Acme", "Tagline"])),
                       "Keep the \"Acme\" element unchanged.")
        // constraint は doNotChange と同期しているが、片方だけでも変更禁止の文にする。
        XCTAssertEqual(InstructionDraft.draft(for: annotation(.constraint)), "Keep this area unchanged.")
    }

    func testCopyAndReplaceUseBeforeAndAfterText() {
        XCTAssertEqual(InstructionDraft.draft(for: annotation(.copy, before: "Email", after: "Work email")),
                       "Change the text \"Email\" to \"Work email\".")
        XCTAssertEqual(InstructionDraft.draft(for: annotation(.copy, after: "Work email", visibleText: ["Email"])),
                       "Change the text of the \"Email\" element to \"Work email\".")
        XCTAssertEqual(InstructionDraft.draft(for: annotation(.replace, before: "Sign in", after: "Log in")),
                       "Replace \"Sign in\" with \"Log in\".")
        XCTAssertEqual(InstructionDraft.draft(for: annotation(.replace, after: "outlined icon")),
                       "Replace this element with \"outlined icon\".")
        // 目標の文言が無ければ、何に変えるかを推測しない。
        XCTAssertNil(InstructionDraft.draft(for: annotation(.copy, before: "Email")))
        XCTAssertNil(InstructionDraft.draft(for: annotation(.copy, before: "Email", after: "  \n ")))
    }

    func testMultilineValuesBecomeOneLine() {
        XCTAssertEqual(InstructionDraft.draft(for: annotation(.copy, before: "Sign\nin", after: "Log\n\n in ")),
                       "Change the text \"Sign in\" to \"Log in\".")
    }

    func testNumericDeltaForAnyTypeExceptNote() {
        let delta = NumericDelta(property: "margin-top", beforeValue: 8, afterValue: 32, unit: "px")
        XCTAssertEqual(InstructionDraft.draft(for: annotation(.spacing, numericDelta: delta)),
                       "Increase margin-top from 8px to 32px.")
        XCTAssertEqual(InstructionDraft.draft(for: annotation(.style, numericDelta:
            NumericDelta(property: "font-size", beforeValue: 17.5, afterValue: 15.125, unit: "pt"))),
                       "Decrease font-size from 17.5pt to 15.13pt.")
        XCTAssertEqual(InstructionDraft.draft(for: annotation(.resize, numericDelta:
            NumericDelta(property: "width", beforeValue: 100, afterValue: 100, unit: "%"))),
                       "Keep width at 100%.")
        XCTAssertNil(InstructionDraft.draft(for: annotation(.note, numericDelta: delta)))
        XCTAssertNil(InstructionDraft.draft(for: annotation(.spacing, numericDelta:
            NumericDelta(property: " ", beforeValue: 1, afterValue: 2, unit: "px"))))
        XCTAssertNil(InstructionDraft.draft(for: annotation(.spacing, numericDelta:
            NumericDelta(property: "gap", beforeValue: .nan, afterValue: 2, unit: "px"))))
    }

    func testCopyWithNumericDeltaJoinsSentences() {
        let delta = NumericDelta(property: "font-weight", beforeValue: 400, afterValue: 600, unit: "")
        XCTAssertEqual(InstructionDraft.draft(for: annotation(.copy, before: "Save", after: "Save changes", numericDelta: delta)),
                       "Change the text \"Save\" to \"Save changes\". Increase font-weight from 400 to 600.")
    }

    func testMoveByAnchorOrDelta() {
        XCTAssertEqual(InstructionDraft.draft(for: annotation(.move, visibleText: ["Help"],
            anchor: DestinationAnchor(relativeTo: "the header", placement: .below))),
                       "Move the \"Help\" element below the header.")
        XCTAssertEqual(InstructionDraft.draft(for: annotation(.move,
            anchor: DestinationAnchor(relativeTo: "A2", placement: .insideEnd))),
                       "Move this element to the end of A2.")
        XCTAssertEqual(InstructionDraft.draft(for: annotation(.move, moveDelta: MoveDelta(dx: -12.4, dy: 24))),
                       "Move this element 24px down and 12px left.")
        XCTAssertEqual(InstructionDraft.draft(for: annotation(.move, moveDelta: MoveDelta(dx: 0, dy: -48)), scale: 2),
                       "Move this element 24pt (48px in the screenshot) up.")
        XCTAssertEqual(InstructionDraft.draft(for: annotation(.move, moveDelta: MoveDelta(dx: 3, dy: 0)), scale: 2),
                       "Move this element 1.5pt (3px in the screenshot) right.")
        XCTAssertNil(InstructionDraft.draft(for: annotation(.move, moveDelta: MoveDelta(dx: 0.2, dy: -0.4))))
        XCTAssertNil(InstructionDraft.draft(for: annotation(.move)))
        // 空の移動先名は使わず、変位があればそちらで書く。
        XCTAssertEqual(InstructionDraft.draft(for: annotation(.move, moveDelta: MoveDelta(dx: 5, dy: 0),
            anchor: DestinationAnchor(relativeTo: "  ", placement: .above))),
                       "Move this element 5px right.")
    }

    func testBehavior() {
        XCTAssertEqual(InstructionDraft.draft(for: annotation(.behavior, behavior:
            BehaviorSpec(trigger: .submit, condition: "form invalid", action: "disable the button and show an inline error"))),
                       "On submit when form invalid: disable the button and show an inline error.")
        XCTAssertEqual(InstructionDraft.draft(for: annotation(.behavior, behavior:
            BehaviorSpec(trigger: .load, condition: "  ", action: "show a spinner"))),
                       "On load: show a spinner.")
        XCTAssertNil(InstructionDraft.draft(for: annotation(.behavior, behavior:
            BehaviorSpec(trigger: .click, condition: nil, action: " "))))
    }

    func testRemoveAndTypesWithoutDetails() {
        XCTAssertEqual(InstructionDraft.draft(for: annotation(.remove, visibleText: ["Cancel"])),
                       "Remove the \"Cancel\" element.")
        XCTAssertEqual(InstructionDraft.draft(for: annotation(.remove)), "Remove this element.")
        for type in [AnnotationType.layout, .spacing, .style, .resize, .add, .note] {
            XCTAssertNil(InstructionDraft.draft(for: annotation(type)), "\(type) has nothing to draft from")
        }
        // layout / style の before/after は状態の説明で、文言ではないため使わない。
        XCTAssertNil(InstructionDraft.draft(for: annotation(.layout, before: "crowded", after: "airy")))
    }

    func testCanFillEmptyInstructionOnlyWhenEmpty() {
        XCTAssertTrue(InstructionDraft.canFillEmptyInstruction(annotation(.remove, instruction: " \n")))
        XCTAssertFalse(InstructionDraft.canFillEmptyInstruction(annotation(.remove, instruction: "Delete it")))
        XCTAssertFalse(InstructionDraft.canFillEmptyInstruction(annotation(.layout)))
    }
}
