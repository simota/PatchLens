import Foundation
import CoreGraphics

/// エージェント用に簡略化した annotations.json を生成する（docs/spec/09）。
/// アプリ内部のプロジェクトデータとは別構造でよい。
struct JSONRenderer {
    struct AgentAnnotation: Encodable {
        var id: String
        var type: String
        var rect: RectValue?
        // beforeAfter モードの明示的な座標フィールド。`rect` に畳み込むと
        // 「どの画像の座標系か」が曖昧になるため、before/after を別フィールドで出力する。
        var beforeRect: RectValue?
        var afterRect: RectValue?
        var instruction: String
        var priority: String
        // copy/replace 等の現状・目標テキスト（nil のときはキーごと省略）。
        var before: String?
        var after: String?
        // 領域内に表示されている文字列（読み順の行）。ソースコード検索の手がかり。空なら省略。
        var visibleText: [String]?
        // 対象の要素がコードのどこにあるかの手がかり（file / component / selector / route）。空なら省略。
        var codeHints: [CodeHint]?
        // J-1: additive fields
        var doNotChange: Bool
        // R-5: 構造化された変更禁止理由（doNotChange のときのみ出力）。
        var reason: String?
        // move: 移動先指定（いずれか一方があれば足りる）と変位（docs/spec/09）。
        var destinationRect: RectValue?
        var destinationAnchor: DestinationAnchor?
        var moveDelta: MoveDelta?
        // 数値プロパティの変更前後（type を問わず使用可）。
        var numericDelta: NumericDelta?
        var behaviorSpec: BehaviorSpec?
        // variants モード: 版ごと矩形と版ごと指示文オーバーライド（docs/spec/16）。
        var variantRects: [VariantRect]?
        var variantInstructions: [VariantInstruction]?
    }

    /// 2注釈間の関係（docs/spec/07）。JSON キー `relation` は kind.rawValue。
    struct AgentRelation: Encodable {
        var id: String
        var from: String
        var to: String
        var relation: String
        var axis: String?
        var note: String?
        // R-2: 任意の目標値（"24px" / "space.400"）。
        var value: String?
    }

    /// 画像をまたぐ「基準→対象」の対応・差異指示（docs/spec/17）。
    struct AgentCorrespondenceEndpoint: Encodable {
        var imageRef: AgentImageRef
        var rect: RectValue
    }

    struct AgentImageRef: Encodable {
        var kind: String
        var value: String
    }

    struct AgentCorrespondence: Encodable {
        var id: String
        var reference: AgentCorrespondenceEndpoint
        var target: AgentCorrespondenceEndpoint
        var parity: String
        var instruction: String
        var priority: String
    }

    /// グローバルデザイン指示（docs/spec/14）。参照スタイルの character / tokenSignature を
    /// 解決して出力に焼き込むことで、エージェントはプリセット定義を知らなくても方向性を解釈できる。
    struct AgentReferenceStyle: Encodable {
        var preset: String?
        var displayName: String?
        var character: String?
        var tokenSignature: [DesignStylePreset.TokenSignatureEntry]?
        var accessibilityCaution: String?
        var referenceImageId: String?
        var note: String?
    }

    struct AgentDirective: Encodable {
        var id: String
        var type: String
        var referenceStyle: AgentReferenceStyle?
        var tokenIntents: [TokenIntent]
        var appliesTo: String
        /// appliesTo の既存文字列契約を維持しつつ、region の正確な座標を渡す。
        var regionRect: RectValue?
        var excludes: [String]
        var doNot: [String]
        var acceptanceCriteria: [String]
        var priority: String
        var note: String?
    }

    /// final annotations / PNG には含めないが、除外の事実と理由を明示して silent omission を防ぐ。
    struct AgentExcludedAnnotation: Encodable {
        var id: String
        var reason: String
    }

    /// variants モードのパネル 1 枚。注釈の `variantRects[].variantKey` と Correspondence の
    /// `imageRef.value`（kind=variant）はこの `key` を指す。`label` は instructions.md の
    /// `Applies to:` / `Rect (<label>):` と同じ表示名で、寸法はその版の Image Coordinate の範囲。
    struct AgentVariant: Encodable {
        var key: String
        var label: String
        var imageWidth: Int
        var imageHeight: Int
    }

    struct AgentPayload: Encodable {
        // J-1: top-level metadata
        var schemaVersion: String
        var screenName: String
        var imageWidth: Int
        var imageHeight: Int
        var goal: String
        /// 画面全体のコード上の手がかり（経路・画面のファイル）。空ならキーごと省略。
        var codeHints: [CodeHint]?
        var mode: String
        /// variants モードだけ出力する（他モードではキーごと省略）。パネルの並び順を保つ。
        var variants: [AgentVariant]?
        var directives: [AgentDirective]
        var annotations: [AgentAnnotation]
        var excludedAnnotations: [AgentExcludedAnnotation]
        var relations: [AgentRelation]
        // 画像をまたぐ対応・差異指示（docs/spec/17）。
        var correspondences: [AgentCorrespondence]
    }

    private func scopeString(_ scope: DirectiveScope) -> String {
        switch scope.scope {
        case .wholeImage:     return "wholeImage"
        case .region:         return "region"
        case .componentClass: return "componentClass: \(scope.componentClass ?? "unspecified")"
        }
    }

    /// Public entry point. imageSize: ソース画像の実ピクセル寸法（0×0 = 不明）。
    func render(project: ProjectDocument, imageSize: CGSize = .zero) throws -> Data {
        // 確定済み注釈の ID 集合。両端がここに含まれる relation のみ出力する（ダングリング除外）。
        let confirmedIDs = Set(project.annotations.filter { $0.status == .confirmed }.map { $0.id })
        // 内部 ID → 表示ラベル（A1..An）。出力 JSON の id / relation.from / relation.to に焼き込む。
        let labels = project.annotationDisplayLabels
        func label(_ id: String) -> String { labels[id] ?? id }
        let payload = AgentPayload(
            schemaVersion: project.schemaVersion,
            screenName: project.screenName,
            imageWidth: Int(imageSize.width),
            imageHeight: Int(imageSize.height),
            goal: project.goal,
            codeHints: CodeHints.normalized(project.codeHints),
            mode: project.mode.rawValue,
            variants: project.mode == .variants
                ? project.images.compactMap { image in
                    image.variant.map { variant in
                        AgentVariant(key: variant.key, label: variant.label,
                                     imageWidth: image.width, imageHeight: image.height)
                    }
                }
                : nil,
            directives: project.directives.map { d in
                AgentDirective(
                    id: d.id,
                    type: d.type.rawValue,
                    referenceStyle: d.referenceStyle.map { ref in
                        let preset = ref.named
                        return AgentReferenceStyle(
                            preset: preset?.rawValue,
                            displayName: preset?.displayName,
                            character: preset?.character,
                            tokenSignature: preset.map { $0.tokenSignature.isEmpty ? nil : $0.tokenSignature } ?? nil,
                            accessibilityCaution: preset?.accessibilityCaution,
                            referenceImageId: ref.referenceImageId,
                            note: ref.note
                        )
                    },
                    tokenIntents: d.tokenIntents,
                    appliesTo: scopeString(d.appliesTo),
                    regionRect: d.appliesTo.scope == .region ? d.appliesTo.regionRect : nil,
                    excludes: d.excludes.map { project.annotationDisplayLabel(for: $0) },
                    doNot: d.doNot,
                    acceptanceCriteria: d.acceptanceCriteria,
                    priority: d.priority.rawValue,
                    note: d.note
                )
            },
            annotations: project.annotations
                .filter { $0.status == .confirmed }
                .map { a in
                    AgentAnnotation(
                        id: label(a.id),
                        type: a.type.rawValue,
                        // rect は single モードの targetRect 用（後方互換）。variants は variantRects、
                        // beforeAfter は beforeRect/afterRect を明示フィールドで出力する（座標系の曖昧さ排除）。
                        rect: project.mode == .variants ? nil : a.targetRect,
                        beforeRect: a.beforeRect,
                        afterRect: a.afterRect,
                        instruction: a.instruction,
                        priority: a.priority.rawValue,
                        before: (a.before?.isEmpty == false) ? a.before : nil,
                        after: (a.after?.isEmpty == false) ? a.after : nil,
                        visibleText: VisibleText.normalized(a.visibleText),
                        codeHints: CodeHints.normalized(a.codeHints),
                        doNotChange: a.doNotChange,
                        reason: a.doNotChange ? a.constraintReason?.rawValue : nil,
                        destinationRect: a.type == .move ? a.destinationRect : nil,
                        destinationAnchor: a.type == .move ? a.destinationAnchor : nil,
                        moveDelta: a.type == .move ? a.moveDelta : nil,
                        numericDelta: a.numericDelta,
                        behaviorSpec: a.type == .behavior ? a.behaviorSpec : nil,
                        variantRects: project.mode == .variants ? a.variantRects : nil,
                        variantInstructions: project.mode == .variants ? a.variantInstructions : nil
                    )
                },
            excludedAnnotations: project.annotations
                .filter { $0.status == .ignored }
                .map { annotation in
                    let reason = annotation.exclusionReason?
                        .trimmingCharacters(in: .whitespacesAndNewlines)
                    return AgentExcludedAnnotation(
                        id: label(annotation.id),
                        reason: reason.flatMap { $0.isEmpty ? nil : $0 }
                            ?? "Reason not provided (invalid exclusion)"
                    )
                },
            relations: project.relations
                .filter { confirmedIDs.contains($0.from) && confirmedIDs.contains($0.to) }
                .map { r in
                    AgentRelation(
                        id: r.id,
                        from: label(r.from),
                        to: label(r.to),
                        relation: r.kind.rawValue,
                        axis: r.axis?.rawValue,
                        note: r.note,
                        value: r.value
                    )
                },
            // 画像をまたぐ対応・差異指示（docs/spec/17）。instruction が空のものも含む（診断器が別途警告する）。
            correspondences: project.correspondences.map { c in
                AgentCorrespondence(
                    id: c.id,
                    reference: AgentCorrespondenceEndpoint(
                        imageRef: AgentImageRef(kind: c.reference.imageRef.kind.rawValue,
                                               value: c.reference.imageRef.value),
                        rect: c.reference.rect
                    ),
                    target: AgentCorrespondenceEndpoint(
                        imageRef: AgentImageRef(kind: c.target.imageRef.kind.rawValue,
                                               value: c.target.imageRef.value),
                        rect: c.target.rect
                    ),
                    parity: c.parity.rawValue,
                    instruction: c.instruction,
                    priority: c.priority.rawValue
                )
            }
        )
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return try encoder.encode(payload)
    }
}
