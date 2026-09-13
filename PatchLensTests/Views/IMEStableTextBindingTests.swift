import SwiftUI
import XCTest
@testable import PatchLens

final class IMEStableTextBindingTests: XCTestCase {
    func testInputReachesDocumentBeforeAnotherRender() {
        var local = "initial"
        var document = "initial"
        let binding = IMEStableTextBinding.make(
            local: Binding(get: { local }, set: { local = $0 }),
            upstream: Binding(get: { document }, set: { document = $0 })
        )

        binding.wrappedValue = "最新の入力"

        // Save / Export may read the document immediately after the input setter returns.
        XCTAssertEqual(document, "最新の入力")
        XCTAssertEqual(local, "最新の入力")
    }

    func testNormalizationDoesNotReplaceTheActiveInputBuffer() {
        var local = "initial"
        var document = "initial"
        var documentWrites = 0
        let localBinding = Binding(get: { local }, set: { local = $0 })
        let binding = IMEStableTextBinding.make(
            local: localBinding,
            upstream: Binding(get: { document }, set: {
                documentWrites += 1
                document = $0.trimmingCharacters(in: .whitespacesAndNewlines)
            })
        )

        binding.wrappedValue = " 入力中 "

        XCTAssertEqual(local, " 入力中 ")
        XCTAssertEqual(document, "入力中")
        XCTAssertEqual(documentWrites, 1)

        // Losing focus synchronizes local state without sending that update back upstream.
        localBinding.wrappedValue = document
        XCTAssertEqual(binding.wrappedValue, "入力中")
        XCTAssertEqual(documentWrites, 1)
    }

    func testUnchangedInputDoesNotCreateAnotherDocumentEdit() {
        var documentWrites = 0
        let binding = IMEStableTextBinding.make(
            local: .constant("same"),
            upstream: Binding(get: { "same" }, set: { _ in documentWrites += 1 })
        )

        binding.wrappedValue = "same"

        XCTAssertEqual(documentWrites, 0)
    }
}
