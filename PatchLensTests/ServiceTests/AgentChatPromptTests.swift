import XCTest
@testable import PatchLens

/// チャット欄へ貼る自己完結の依頼文（docs/spec/09「Clipboard prompt」）。
final class AgentChatPromptTests: XCTestCase {

    private let contract = """
    # UI Change Request

    ## Changes

    ### A1 - Spacing
    Instruction: Increase the space above the button.

    ## Do not change
    - A2: Keep the logo.

    ## When you are done
    Report back by ID:
    - A1: what you changed for each, or why you left it unchanged.

    """

    func testEmbedsTheContractVerbatimAfterThePreamble() {
        let prompt = AgentChatPrompt.render(instructionsMarkdown: contract, mode: .single, protectedLabels: ["A2"])
        XCTAssertEqual(prompt, """
        I attached `annotated.png`. It and the UI change contract below describe the same request: \
        every change has an ID (A1, A2, …) that appears both on the image and in the contract.

        - The image is the current screen with each change marked by its ID.
        - Apply each item under "Changes" as described. The contract wins if it and the image disagree.
        - Keep A2 unchanged, and do not change behavior, routing or data flow unless an item asks for it.
        - If the image did not come through, say so instead of guessing positions or sizes.
        - When you are done, report back by ID as the contract's last section asks.

        ```markdown
        \(contract.dropLast())
        ```

        """)
    }

    func testModeSentenceAndProtectedListWording() {
        let beforeAfter = AgentChatPrompt.render(instructionsMarkdown: "# UI Change Request\n", mode: .beforeAfter,
                                                 protectedLabels: [])
        XCTAssertTrue(beforeAfter.contains("BEFORE (current) and AFTER (target)"), beforeAfter)
        XCTAssertTrue(beforeAfter.contains("- Do not change behavior, routing or data flow unless an item asks for it."))
        XCTAssertFalse(beforeAfter.contains("report back by ID"), "no report section in the contract, so none is asked")

        let variants = AgentChatPrompt.render(instructionsMarkdown: "x", mode: .variants, protectedLabels: ["A1", "A2", "A3"])
        XCTAssertTrue(variants.contains("one panel per variant"))
        XCTAssertTrue(variants.contains("Keep A1, A2, and A3 unchanged"))
        XCTAssertTrue(AgentChatPrompt.render(instructionsMarkdown: "x", mode: .single, protectedLabels: ["A1", "A2"])
            .contains("Keep A1 and A2 unchanged"))
    }

    /// 本文のコードフェンスやバッククォートの連続で、埋め込みの区切りが途中で閉じない。
    func testFenceIsLongerThanAnyBacktickRunInTheContract() {
        XCTAssertEqual(AgentChatPrompt.fence(for: "plain `code`"), "```")
        XCTAssertEqual(AgentChatPrompt.fence(for: "Visible text: ````x````"), "`````")
        let prompt = AgentChatPrompt.render(instructionsMarkdown: "```\ninner\n```\n", mode: .single, protectedLabels: [])
        XCTAssertTrue(prompt.hasSuffix("````markdown\n```\ninner\n```\n````\n"), prompt)
    }

    func testCRLFContractIsNormalized() {
        let prompt = AgentChatPrompt.render(instructionsMarkdown: "a\r\nb\r\n", mode: .single, protectedLabels: [])
        XCTAssertFalse(prompt.contains("\r"))
        XCTAssertTrue(prompt.hasSuffix("```markdown\na\nb\n```\n"))
    }

    func testProtectedLabelsAreConfirmedDoNotChangeInDisplayOrder() {
        var project = ProjectDocument.empty()
        func make(_ id: String, _ doNotChange: Bool, _ status: AnnotationStatus) -> Annotation {
            Annotation(id: id, type: doNotChange ? .constraint : .spacing, mode: .single,
                       targetRect: RectValue(x: 0, y: 0, width: 10, height: 10),
                       beforeRect: nil, afterRect: nil, callout: nil, instruction: "x",
                       before: nil, after: nil, priority: .medium, classification: nil,
                       doNotChange: doNotChange, tags: [], status: status)
        }
        project.annotations = [make("A7", true, .confirmed), make("A2", false, .confirmed),
                               make("A3", true, .candidate), make("A9", true, .confirmed)]
        XCTAssertEqual(AgentChatPrompt.protectedLabels(in: project),
                       [project.annotationDisplayLabel(for: "A7"), project.annotationDisplayLabel(for: "A9")])
    }
}
