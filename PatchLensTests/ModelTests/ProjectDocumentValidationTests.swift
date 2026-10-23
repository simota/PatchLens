import XCTest
@testable import PatchLens

final class ProjectDocumentValidationTests: XCTestCase {
    func testDecodeRejectsDuplicateAnnotationIDs() throws {
        var project = ProjectDocument.empty()
        project.annotations = [annotation(id: "A1"), annotation(id: "A1")]
        try assertRejected(project)
    }

    func testDecodeRejectsInvalidCounters() throws {
        for sequence in [-1, -2] {
            var project = ProjectDocument.empty()
            project.annotationSeq = sequence
            try assertRejected(project)
        }
        for round in [-1, 0] {
            var project = ProjectDocument.empty()
            project.round = round
            try assertRejected(project)
        }
    }

    func testDecodeAcceptsCurrentAndOlderSchemaVersions() throws {
        for version in [ProjectDocument.currentSchemaVersion, "1.0.0", "1.4.9", "0.9.0"] {
            var project = ProjectDocument.empty()
            project.schemaVersion = version
            let decoded = try JSONDecoder().decode(ProjectDocument.self, from: JSONEncoder().encode(project))
            XCTAssertEqual(decoded.schemaVersion, version)
        }
    }

    func testDecodeRejectsNewerOrMalformedSchemaVersions() throws {
        // 新しい版のキーを捨てたまま現行版として再保存させない。
        for version in ["1.5.1", "1.6.0", "2.0.0", "1.10.0", "1.5", "1.5.0-beta", "v1.5.0", "", "1..0"] {
            var project = ProjectDocument.empty()
            project.schemaVersion = version
            let data = try JSONEncoder().encode(project)
            XCTAssertThrowsError(try JSONDecoder().decode(ProjectDocument.self, from: data), version) { error in
                guard case PatchLensError.unsupportedSchemaVersion(let rejected) = error else {
                    return XCTFail("Expected unsupportedSchemaVersion for \(version), got \(error)")
                }
                XCTAssertEqual(rejected, version)
            }
        }
    }

    func testSaveNormalizesOlderSchemaVersionToCurrent() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("schema-version-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        var project = ProjectDocument.empty()
        project.schemaVersion = "1.0.0"
        let package = root.appendingPathComponent("Legacy.patchlens", isDirectory: true)
        try ProjectStore().save(project, to: package)

        XCTAssertEqual(try ProjectStore().load(from: package).schemaVersion, ProjectDocument.currentSchemaVersion)
    }

    func testDecodeStillRepairsLegacyAnnotationSequence() throws {
        var project = ProjectDocument.empty()
        project.annotationSeq = 2
        project.annotations = [annotation(id: "A12"), annotation(id: "A3")]

        let decoded = try JSONDecoder().decode(ProjectDocument.self, from: JSONEncoder().encode(project))

        XCTAssertEqual(decoded.annotationSeq, 12)
        XCTAssertEqual(decoded.annotations.map(\.id), ["A12", "A3"])
    }

    func testLegacySequenceRepairDoesNotReuseIDsReferencedByRoundHistory() throws {
        // annotationSeq を持たない旧ファイルで、A3 は削除済みだが過去ラウンドの残差として参照されている。
        var project = ProjectDocument.empty()
        project.annotations = [annotation(id: "A1"), annotation(id: "A2")]
        project.round = 3
        project.roundHistory = [
            ConformanceRound(round: 1, verdicts: [
                ConformanceVerdict(annotationID: "A4", verdict: .satisfied, changedPixelRatio: 0.2, source: .auto)
            ], resolvedCount: 1, residualIDs: ["A3"])
        ]
        project.verdicts = [
            ConformanceVerdict(annotationID: "A5", verdict: .unclear, changedPixelRatio: 0, source: .auto)
        ]
        var json = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(project)) as? [String: Any])
        json.removeValue(forKey: "annotationSeq")

        let decoded = try JSONDecoder().decode(
            ProjectDocument.self, from: JSONSerialization.data(withJSONObject: json))

        XCTAssertEqual(decoded.annotationSeq, 5)
    }

    func testDecodePreservesRepresentableCounterValues() throws {
        var project = ProjectDocument.empty()
        project.annotationSeq = Int.max
        project.round = Int.max
        project.annotations = [annotation(id: "A\(Int.max)")]

        let decoded = try JSONDecoder().decode(ProjectDocument.self, from: JSONEncoder().encode(project))

        XCTAssertEqual(decoded.annotationSeq, Int.max)
        XCTAssertEqual(decoded.round, Int.max)
    }

    func testDecodeRejectsUnrepresentableAndNegativeRectangles() throws {
        let rectangles = [
            RectValue(x: 1e300, y: 0, width: 10, height: 10),
            RectValue(x: 0, y: -1e300, width: 10, height: 10),
            RectValue(x: 0, y: 0, width: -1, height: 10),
            RectValue(x: 0, y: 0, width: 10, height: -1),
            RectValue(x: 7e18, y: 0, width: 7e18, height: 10)
        ]
        for rectangle in rectangles {
            var project = ProjectDocument.empty()
            var item = annotation(id: "A1")
            item.targetRect = rectangle
            project.annotations = [item]
            try assertRejected(project)
        }
    }

    func testDecodeRejectsUnrepresentablePointsAndMoveDeltas() throws {
        let invalidPoint = Data(#"{"x":1e300,"y":0}"#.utf8)
        XCTAssertThrowsError(try JSONDecoder().decode(PointValue.self, from: invalidPoint))
        let invalidDelta = Data(#"{"dx":0,"dy":-1e300}"#.utf8)
        XCTAssertThrowsError(try JSONDecoder().decode(MoveDelta.self, from: invalidDelta))
    }

    func testGeometryRoundTripPreservesFractionalAndOffImageCoordinates() throws {
        let rectangle = RectValue(x: -12.25, y: -8.5, width: 0, height: 30.75)
        let point = PointValue(x: -12.25, y: 30.75)
        let delta = MoveDelta(dx: -0.25, dy: 30.75)
        XCTAssertEqual(try JSONDecoder().decode(RectValue.self, from: JSONEncoder().encode(rectangle)), rectangle)
        XCTAssertEqual(try JSONDecoder().decode(PointValue.self, from: JSONEncoder().encode(point)), point)
        XCTAssertEqual(try JSONDecoder().decode(MoveDelta.self, from: JSONEncoder().encode(delta)), delta)
    }

    func testDecodeRejectsOutOfRangeDiffAndVerdictRatios() throws {
        for ratio in [-0.1, 1.1, 1e300] {
            var project = ProjectDocument.empty()
            project.diffGroups = [DiffGroup(id: "D1", status: .candidate, beforeRect: nil, afterRect: nil,
                                           diffPixels: 1, classification: "changed", confidence: ratio)]
            try assertRejected(project)

            project.diffGroups = []
            let verdict = ConformanceVerdict(annotationID: "A1", verdict: .unclear,
                                             changedPixelRatio: ratio, source: .auto)
            project.verdicts = [verdict]
            try assertRejected(project)

            project.verdicts = []
            project.roundHistory = [ConformanceRound(round: 1, verdicts: [verdict], resolvedCount: 0, residualIDs: ["A1"])]
            try assertRejected(project)
        }
    }

    func testDecodeRejectsInvalidBlurRadiusAndZoomMagnification() throws {
        for value in [-1.0, 0, 1e300] {
            var project = ProjectDocument.empty()
            project.redactions = [Redaction(id: "M1", rect: RectValue(x: 0, y: 0, width: 10, height: 10),
                                             style: .blur, radius: value)]
            try assertRejected(project)

            project.redactions = []
            project.zoomInsets = [ZoomInset(id: "Z1", annotationId: "A1", title: "Detail",
                                            beforeCropRect: nil, afterCropRect: nil,
                                            magnification: value, caption: nil)]
            try assertRejected(project)
        }
    }

    private func assertRejected(_ project: ProjectDocument, file: StaticString = #filePath, line: UInt = #line) throws {
        let data = try JSONEncoder().encode(project)
        XCTAssertThrowsError(try JSONDecoder().decode(ProjectDocument.self, from: data), file: file, line: line) { error in
            guard case DecodingError.dataCorrupted = error else {
                return XCTFail("Expected dataCorrupted, got \(error)", file: file, line: line)
            }
        }
    }

    private func annotation(id: String) -> Annotation {
        Annotation(id: id, type: .layout, mode: .single,
                   targetRect: RectValue(x: 0, y: 0, width: 16, height: 16),
                   beforeRect: nil, afterRect: nil, callout: nil, instruction: "Adjust layout",
                   before: nil, after: nil, priority: .medium, classification: nil,
                   doNotChange: false, tags: [], status: .confirmed)
    }
}
