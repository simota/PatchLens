import XCTest
import CoreGraphics
@testable import PatchLens

final class DirectiveExclusionLabelsTests: XCTestCase {
    @MainActor
    func testDisplayedLabelsResolveAfterAnnotationDeletion() throws {
        let viewModel = ProjectViewModel()
        let first = try XCTUnwrap(viewModel.addRectangleAnnotation(
            from: .zero, to: CGPoint(x: 40, y: 40), mapper: CoordinateMapper()
        ))
        let second = try XCTUnwrap(viewModel.addRectangleAnnotation(
            from: .zero, to: CGPoint(x: 40, y: 40), mapper: CoordinateMapper()
        ))
        let third = try XCTUnwrap(viewModel.addRectangleAnnotation(
            from: .zero, to: CGPoint(x: 40, y: 40), mapper: CoordinateMapper()
        ))
        viewModel.deleteAnnotation(id: first.id)

        XCTAssertEqual(viewModel.project.annotationDisplayLabel(for: second.id), "A1")
        XCTAssertEqual(viewModel.project.annotationDisplayLabel(for: third.id), "A2")
        XCTAssertEqual(
            DirectiveExclusionLabels.annotationIDs(from: "A2, A1\nA2", in: viewModel.project),
            [third.id, second.id]
        )
        // Internal A3 still exists, but the canvas has no displayed A3.
        XCTAssertNil(DirectiveExclusionLabels.annotationIDs(from: third.id, in: viewModel.project))
        XCTAssertNil(DirectiveExclusionLabels.annotationIDs(from: "A1, A", in: viewModel.project))
        XCTAssertEqual(DirectiveExclusionLabels.annotationIDs(from: "", in: viewModel.project), [])
    }
}
