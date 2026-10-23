import Foundation

/// Trace Path の Export readiness。UI の複数箇所で同じ判定を使うため、純粋な値として集約する。
struct ExportReadiness: Equatable {
    let totalCount: Int
    let includedCount: Int
    let needsWorkCount: Int
    let excludedCount: Int
    let invalidExclusionCount: Int
    let blockingDiagnosticCount: Int
    let hasImage: Bool

    var canExport: Bool {
        hasImage && needsWorkCount == 0 && invalidExclusionCount == 0 && blockingDiagnosticCount == 0
    }

    var blockingReason: String? {
        if !hasImage { return "Open an image before exporting." }
        if needsWorkCount > 0 {
            let noun = needsWorkCount == 1 ? "annotation" : "annotations"
            return "Resolve \(needsWorkCount) \(noun) that still need work."
        }
        if invalidExclusionCount > 0 {
            let noun = invalidExclusionCount == 1 ? "annotation" : "annotations"
            return "Add a reason for \(invalidExclusionCount) excluded \(noun)."
        }
        if blockingDiagnosticCount > 0 {
            let noun = blockingDiagnosticCount == 1 ? "issue" : "issues"
            return "Resolve \(blockingDiagnosticCount) readability \(noun)."
        }
        return nil
    }
}

extension ProjectViewModel {
    var exportReadiness: ExportReadiness {
        let annotations = project.annotations
        let diagnostics = ReadabilityDiagnostics().run(on: project, config: project.exportConfig)
        let blockingDiagnostics = diagnostics.filter { $0.severity != .info }
        return ExportReadiness(
            totalCount: annotations.count,
            includedCount: annotations.filter { $0.status == .confirmed }.count,
            needsWorkCount: annotations.filter { $0.status == .candidate }.count,
            excludedCount: annotations.filter {
                $0.status == .ignored && !($0.exclusionReason?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true)
            }.count,
            invalidExclusionCount: annotations.filter {
                $0.status == .ignored && ($0.exclusionReason?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true)
            }.count,
            blockingDiagnosticCount: blockingDiagnostics.count,
            hasImage: !project.images.isEmpty
        )
    }

    func updateAnnotationStatus(_ status: AnnotationStatus, for id: Annotation.ID) {
        guard let index = project.annotations.firstIndex(where: { $0.id == id }) else { return }
        project.annotations[index].status = status
        if status != .ignored {
            project.annotations[index].exclusionReason = nil
        }
    }

    /// 空白だけの理由は未入力（nil）として保持する。空文字を残すと project.json が
    /// schema（`exclusionReason` は非空白必須、未入力ならキー省略）に違反する。
    func updateExclusionReason(_ reason: String, for id: Annotation.ID) {
        guard let index = project.annotations.firstIndex(where: { $0.id == id }) else { return }
        let isBlank = reason.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        project.annotations[index].exclusionReason = isBlank ? nil : reason
    }
}
