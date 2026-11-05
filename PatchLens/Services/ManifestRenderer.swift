import Foundation
import CoreGraphics

/// エクスポートパッケージの「機械可読の消費契約」`manifest.json` を生成する（docs/spec/09）。
/// エージェントが推測なしに、どのファイルをどの順で読み、座標系をどう解釈し、矛盾時にどれを正とするかを
/// 一意に判断できるようにする。注釈データが single source of truth であり、manifest もそこから描画される。
struct ManifestRenderer {
    /// manifest.json のスキーマバージョン（project.json の schemaVersion とは独立）。
    static let manifestSchemaVersion = "1.0.0"

    struct ManifestFile: Encodable {
        var name: String
        var role: String
    }

    struct ManifestImage: Encodable {
        /// ソース画像の実ピクセル幅・高さ（注釈 rect と同じ座標系）。
        var width: Int
        var height: Int
        /// Retina 等の論理→ピクセル倍率（例: 2.0）。注釈 rect は既にピクセル単位なので参考情報。
        var scale: Double
    }

    /// コピー後の PNG と、その画像座標を使うパネルの明示的な対応。
    /// ファイル名の正規化・衝突回避後も ImageRef の元キーを保持する。
    struct ManifestSourceImage: Encodable {
        var imageRef: ImageRef
        var file: String
        var width: Int
        var height: Int
    }

    struct CoordinateSystem: Encodable {
        /// 原点。常に画像左上。
        var origin: String
        /// 単位。常に画像の実ピクセル。
        var unit: String
    }

    /// 矛盾時にどのファイルを正とするか（関心ごと単位）。フラット優先度より誤読しにくい。
    struct SourceOfTruth: Encodable {
        var intent: String
        var geometry: String
        var visual: String
        var note: String
    }

    /// 注釈 ID → ピクセル座標の対応。確定注釈のみ。注釈データから描画されるため annotations.json と一致する。
    struct ManifestAnnotation: Encodable {
        var id: String
        /// single モードの targetRect（後方互換）。variants では nil。
        var rect: RectValue?
        /// beforeAfter モードの明示的な座標フィールド。`rect` に畳み込むと
        /// 「どの画像の座標系か」が曖昧になるため、before/after を別フィールドで出力する。
        var beforeRect: RectValue?
        var afterRect: RectValue?
    }

    /// `type`（Annotation）と `actionVerb`（Correspondence）の全取り得る値を意味付きで列挙する。
    /// instructions.md / annotations.json はこれらの値を生の文字列で出すだけなので、
    /// エージェントが推測に頼らず解釈できるよう manifest 側に語彙定義を持つ（docs/spec/09）。
    /// enum の `allCases` から機械的に導出するため、値の追加漏れが起きない（exhaustive）。
    struct ManifestGlossary: Encodable {
        var type: [String: String]
        var actionVerb: [String: String]
    }

    struct Manifest: Encodable {
        var schemaVersion: String
        var generator: String
        var kind: String
        var mode: String
        var coordinateSystem: CoordinateSystem
        var image: ManifestImage
        var files: [ManifestFile]
        var readOrder: [String]
        var sourceOfTruth: SourceOfTruth
        var glossary: ManifestGlossary
        var annotations: [ManifestAnnotation]
        /// nil は対応表を持たない旧呼び出し。空配列は同梱画像の対応なしを明示する。
        var sourceImages: [ManifestSourceImage]?
    }

    /// `Annotation.type` の 1 行英語説明。AnnotationType.allCases と 1 対 1（Codable テストで網羅性を検証）。
    private static let typeGlossary: [AnnotationType: String] = [
        .layout: "Structural/positional layout change (alignment, flex/grid arrangement, etc.).",
        .spacing: "Change to margin, padding, or gap between elements.",
        .copy: "Text content change (wording, labels, copy).",
        .style: "Visual style change (color, typography, border, shadow, etc.) not covered by spacing/layout.",
        .move: "Relocate an element; see destination rect/anchor and delta fields.",
        .resize: "Change an element's width and/or height.",
        .add: "Introduce a new element that does not currently exist.",
        .remove: "Delete an existing element.",
        .replace: "Swap an existing element for a different one (not a plain copy edit).",
        .constraint: "Not a change to make — marks an area that must stay unchanged (doNotChange=true).",
        .behavior: "Non-visual interaction/state change (trigger/condition/action); see behaviorSpec.",
        .note: "Free-form context; not a directive to implement."
    ]

    /// `Correspondence.actionVerb`（ParityKind 由来）の 1 行英語説明。ParityKind.allCases と 1 対 1。
    private static let actionVerbGlossary: [ParityKind: String] = [
        .missing: "ADD — element exists in the reference image but is missing in the target; add it.",
        .mismatch: "ALIGN — element exists in both but differs; make the target match the reference.",
        .extra: "REMOVE — element exists in the target but not in the reference; remove it.",
        .shouldMatch: "MATCH — difference not detailed, but target and reference should be aligned."
    ]

    private static func makeGlossary() -> ManifestGlossary {
        var type: [String: String] = [:]
        for c in AnnotationType.allCases {
            type[c.rawValue] = typeGlossary[c] ?? ""
        }
        var actionVerb: [String: String] = [:]
        for c in ParityKind.allCases {
            actionVerb[c.actionVerbRawValue] = actionVerbGlossary[c] ?? ""
        }
        return ManifestGlossary(type: type, actionVerb: actionVerb)
    }

    /// `imageSize`: ソース画像の実ピクセル寸法。`scale`: ソース ImageAsset の倍率（既定 1）。
    /// `hasConformance` / `hasSourceImages` / `hasHumanSummary` / `hasHumanAnnotatedImage`:
    /// 実際に書き出されたファイルに合わせて `files` と `readOrder` を構成する。
    /// 人間向け 2 ファイルは best-effort で片方だけ成功し得るため、個別フラグで存在を判定する。
    func render(
        project: ProjectDocument,
        imageSize: CGSize,
        scale: Double,
        hasConformance: Bool,
        hasSourceImages: Bool,
        hasHumanSummary: Bool,
        hasHumanAnnotatedImage: Bool,
        sourceImages: [ManifestSourceImage]? = nil
    ) throws -> Data {
        var files: [ManifestFile] = [
            ManifestFile(name: "manifest.json", role: "this file — machine-readable consumption contract"),
            ManifestFile(name: "instructions.md", role: "LLM-facing change instructions; each item has a stable ID (A1, A2 ...)"),
            ManifestFile(name: "annotated.png", role: "visual reference with annotation IDs burned in"),
            ManifestFile(name: "annotations.json", role: "structured annotation geometry (rects in image pixels, origin top-left)")
        ]
        var readOrder = ["manifest.json", "instructions.md", "annotated.png", "annotations.json"]
        if hasConformance {
            files.append(ManifestFile(name: "conformance.md", role: "conformance verdicts for the requested changes"))
            readOrder.append("conformance.md")
        }
        if hasSourceImages {
            files.append(ManifestFile(name: "source-images/", role: "original, un-annotated screenshots"))
        }
        if hasHumanSummary {
            files.append(ManifestFile(name: "human_summary.md", role: "human-facing review summary (not for the agent)"))
        }
        if hasHumanAnnotatedImage {
            files.append(ManifestFile(name: "human_annotated.png", role: "human-facing annotated image (not for the agent)"))
        }

        // 注釈 ID → rect。JSONRenderer と同一の選択規則（confirmed のみ、variants は rect なし）。
        // id は annotated.png のバッジと一致させるため表示ラベル（配列順 A1..An）を使う。
        let labels = project.annotationDisplayLabels
        let annotations: [ManifestAnnotation] = project.annotations
            .filter { $0.status == .confirmed }
            .map { a in
                // rect は single モードの targetRect 用（後方互換）。beforeAfter は
                // beforeRect/afterRect を明示フィールドで出力する（JSONRenderer と同一の選択規則）。
                let rect = project.mode == .variants ? nil : a.targetRect
                return ManifestAnnotation(id: labels[a.id] ?? a.id, rect: rect,
                                          beforeRect: a.beforeRect, afterRect: a.afterRect)
            }

        let manifest = Manifest(
            schemaVersion: Self.manifestSchemaVersion,
            generator: "PatchLens",
            kind: "ui-change-request",
            mode: project.mode.rawValue,
            coordinateSystem: CoordinateSystem(origin: "top-left", unit: "image-pixel"),
            image: ManifestImage(
                width: Int(imageSize.width),
                height: Int(imageSize.height),
                scale: scale
            ),
            files: files,
            readOrder: readOrder,
            sourceOfTruth: SourceOfTruth(
                intent: "instructions.md",
                geometry: "annotations.json",
                visual: "annotated.png",
                note: "All files are rendered from one annotation dataset and should agree. "
                    + "If they appear to differ, use the file named for that concern; "
                    + "annotated.png is a visual reference and is never authoritative for values."
            ),
            glossary: Self.makeGlossary(),
            annotations: annotations,
            sourceImages: sourceImages
        )

        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return try encoder.encode(manifest)
    }
}
