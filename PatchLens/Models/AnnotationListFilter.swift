import Foundation

/// Changes 一覧の状態別絞り込み。件数の数え方は ExportReadiness と同じ規則に揃える
/// （「要確認」= Needs work + 理由のない Excluded。見出しの `Review · N changes` と一致する）。
enum AnnotationListScope: String, CaseIterable, Identifiable {
    case all
    case needsReview
    case included
    case excluded
    case doNotChange

    var id: String { rawValue }

    var title: String {
        switch self {
        case .all: return "All"
        case .needsReview: return "Needs review"
        case .included: return "Included"
        case .excluded: return "Excluded"
        case .doNotChange: return "Do Not Change"
        }
    }

    func contains(_ annotation: Annotation) -> Bool {
        switch self {
        case .all:
            return true
        case .needsReview:
            return annotation.status == .candidate
                || (annotation.status == .ignored && !AnnotationListFilter.hasExclusionReason(annotation))
        case .included:
            return annotation.status == .confirmed
        case .excluded:
            return annotation.status == .ignored
        case .doNotChange:
            return annotation.doNotChange
        }
    }
}

/// Changes 一覧の検索・絞り込み（表示専用。保存・出力・番号付けには影響しない）。
///
/// 検索語は空白で区切った語の AND。大文字小文字・濁点などの発音区別・全角半角を区別しない。
/// `A3` のような表示ラベル形式の語は、部分一致で A30 なども拾わないよう表示ラベルと完全一致で照合する。
/// 照合対象は、表示ラベル・種類・優先度・状態・指示文・変更前後の値・画面上の文字・コード上の手がかり・分類・タグ・除外理由・
/// 保護理由・版別指示・適用先の版ラベル。内部 ID（表示ラベルと異なり得る）は混乱を避けるため照合しない。
struct AnnotationListFilter: Equatable {
    var query: String = ""
    var scope: AnnotationListScope = .all

    /// 何らかの絞り込みが有効か。
    var isActive: Bool { scope != .all || !tokens.isEmpty }

    private var tokens: [String] {
        query.split(whereSeparator: { $0.isWhitespace }).map(String.init)
    }

    /// 一覧に表示する注釈（元の並び順を保つ）。
    func apply(to project: ProjectDocument) -> [Annotation] {
        guard isActive else { return project.annotations }
        let labels = project.annotationDisplayLabels
        let variantLabels = project.variantLabelsByKey
        return project.annotations.filter { annotation in
            matches(annotation, displayLabel: labels[annotation.id] ?? annotation.id, variantLabels: variantLabels)
        }
    }

    func matches(_ annotation: Annotation, displayLabel: String, variantLabels: [String: String] = [:]) -> Bool {
        guard scope.contains(annotation) else { return false }
        let terms = tokens
        guard !terms.isEmpty else { return true }
        let haystack = Self.searchableFields(of: annotation, variantLabels: variantLabels)
        return terms.allSatisfy { term in
            if Self.isDisplayLabelTerm(term) {
                return term.compare(displayLabel, options: [.caseInsensitive, .widthInsensitive]) == .orderedSame
            }
            return displayLabel.range(of: term, options: Self.searchOptions) != nil
                || haystack.contains { $0.range(of: term, options: Self.searchOptions) != nil }
        }
    }

    static func hasExclusionReason(_ annotation: Annotation) -> Bool {
        !(annotation.exclusionReason?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true)
    }

    // MARK: - Private

    private static let searchOptions: String.CompareOptions = [.caseInsensitive, .diacriticInsensitive, .widthInsensitive]

    /// `A` + 数字（全角を含む）だけの語。
    private static func isDisplayLabelTerm(_ term: String) -> Bool {
        let normalized = term.applyingTransform(.fullwidthToHalfwidth, reverse: false) ?? term
        guard let first = normalized.first, first == "A" || first == "a" else { return false }
        let digits = normalized.dropFirst()
        return !digits.isEmpty && digits.allSatisfy { $0.isASCII && $0.isNumber }
    }

    private static func searchableFields(of annotation: Annotation, variantLabels: [String: String]) -> [String] {
        var fields: [String] = [
            annotation.type.rawValue,
            annotation.priority.rawValue,
            annotation.status.displayName,
            annotation.instruction
        ]
        if let before = annotation.before { fields.append(before) }
        if let after = annotation.after { fields.append(after) }
        fields.append(contentsOf: annotation.visibleText ?? [])
        fields.append(contentsOf: (annotation.codeHints ?? []).map(\.value))
        if let classification = annotation.classification { fields.append(classification) }
        if let reason = annotation.exclusionReason { fields.append(reason) }
        if annotation.doNotChange {
            fields.append("Do Not Change")
            if let reason = annotation.constraintReason { fields.append(reason.displayName) }
        }
        fields.append(contentsOf: annotation.tags)
        for item in annotation.variantInstructions ?? [] {
            fields.append(item.instruction)
        }
        for rect in annotation.variantRects ?? [] {
            fields.append(variantLabels[rect.variantKey] ?? rect.variantKey)
        }
        return fields
    }
}
