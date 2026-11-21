import Foundation

enum AnnotationType: String, Codable, CaseIterable {
    case layout
    case spacing
    case copy
    case style
    case move
    case resize
    case add
    case remove
    case replace
    case constraint
    /// 振る舞い／インタラクション／状態変更の意図（視覚変更ではない）。`behaviorSpec` を伴う。
    case behavior
    case note
}

enum AnnotationPriority: String, Codable, CaseIterable {
    case high
    case medium
    case low
}

enum AnnotationStatus: String, Codable, CaseIterable {
    case candidate
    case confirmed
    case ignored

    var displayName: String {
        switch self {
        case .candidate: return "Needs work"
        case .confirmed: return "Included"
        case .ignored:   return "Excluded"
        }
    }

    var systemImage: String {
        switch self {
        case .candidate: return "circle.dashed"
        case .confirmed: return "checkmark.circle.fill"
        case .ignored:   return "minus.circle.fill"
        }
    }

    var canvasGlyph: String {
        switch self {
        case .candidate: return "◇"
        case .confirmed: return "✓"
        case .ignored:   return "⊘"
        }
    }
}

/// 注釈の視覚的形状（描画の種類）。旧プロジェクト互換のため既定は `.rect`。
enum AnnotationShape: String, Codable {
    case rect
    case arrow
    case text
    /// 自由曲線。`pathPoints`（Image Coordinate）に点列を持つ。LLM 消費は `targetRect`(bbox) 経由で、
    /// 点列はキャンバス／書き出しの人間可読レンダリング専用（docs/spec/07 の shape=見せ方 原則）。
    case freehand
}

/// `doNotChange=true` の constraint 注釈に付与する「なぜ変えないか」の構造化理由（docs/spec/07）。
/// 自由記述に頼らずエージェントが理由を機械的に解釈できるようにする。`doNotChange` が真のときのみ意味を持つ。
enum ConstraintReason: String, Codable, CaseIterable {
    case brandLock
    case legalLock
    case layoutLock
    case accessibility
    case dataIntegrity
    case other

    /// Markdown / UI 用のハイフン区切り可読表記（brandLock → "brand-lock"）。
    var displayName: String {
        switch self {
        case .brandLock:     return "brand-lock"
        case .legalLock:     return "legal-lock"
        case .layoutLock:    return "layout-lock"
        case .accessibility: return "accessibility"
        case .dataIntegrity: return "data-integrity"
        case .other:         return "other"
        }
    }
}

/// variants モード（docs/spec/16）の版ごとの矩形。1 つの注釈が複数 variant の rect を持つことで
/// 「同じ変更が Web 版にも App 版にもある」を単一 ID で表現する（ID 連携）。
/// `rect` の座標系はその variant 画像の Image Coordinate（プラットフォーム間でピクセルは揃わない）。
struct VariantRect: Codable, Equatable {
    var variantKey: String
    var rect: RectValue
    /// 版ごとに吹き出しを変える場合の指定。無ければ注釈共通の `callout` を使う。
    var callout: Callout?
}

/// variants モードで版ごとに指示文を上書きする（任意）。無ければ注釈共通の `instruction` を使う。
struct VariantInstruction: Codable, Equatable {
    var variantKey: String
    var instruction: String
}

/// 注釈は画像に焼き込まず構造化データとして保持する（docs/spec/07）。
/// 画像・Markdown・JSON はすべてこのデータからレンダリングする。
struct Annotation: Codable, Identifiable, Equatable {
    var id: String
    var type: AnnotationType
    var mode: ProjectMode
    var targetRect: RectValue?
    var beforeRect: RectValue?
    var afterRect: RectValue?
    /// variants モード（docs/spec/16）の版ごと矩形。mode=variants のとき 1 件以上を持つ。
    var variantRects: [VariantRect]?
    /// variants モードの版ごと指示文オーバーライド（任意）。
    var variantInstructions: [VariantInstruction]?
    /// type=move（single モード）の移動先。`targetRect` を移動元、これを移動先とする（docs/spec/07）。
    var destinationRect: RectValue?
    /// 移動先をレイアウト関係で表す場合の指定（`destinationRect` の代替/補足）。
    var destinationAnchor: DestinationAnchor?
    /// 移動の変位（描画/Markdown 用の導出値）。
    var moveDelta: MoveDelta?
    var callout: Callout?
    var instruction: String
    var before: String?
    var after: String?
    var priority: AnnotationPriority
    var classification: String?
    var doNotChange: Bool
    /// `doNotChange=true` のときに「なぜ変えないか」を構造化して保持する（docs/spec/07）。任意。
    var constraintReason: ConstraintReason?
    /// 数値プロパティの変更前後を構造化して保持する（例: padding 8px→16px）。任意。
    var numericDelta: NumericDelta?
    /// `type=behavior` の振る舞い意図を構造化して保持する（trigger/condition/action）。任意。
    var behaviorSpec: BehaviorSpec?
    var tags: [String]
    var status: AnnotationStatus
    /// Export から除外する理由。`status=ignored` のとき必須として readiness gate で検証する。
    var exclusionReason: String?
    /// 視覚的形状。旧プロジェクト（`shape` 欠落）は `.rect` として復元する。
    var shape: AnnotationShape
    /// `shape=freehand` の描画点列（Image Coordinate、実ピクセル）。他形状では nil。
    /// `targetRect` は常にこの点列のバウンディングボックスを保持し、機械可読シグナルとして使う。
    var pathPoints: [PointValue]?
    /// 領域内に表示されている文字列（1 要素 = 1 行、読み順）。エージェントがソースコードを検索して
    /// 対象の要素を特定するための手がかりで、指示ではない。手入力、または画像から読み取る
    /// （`VisibleText`）。空なら nil（キーごと省略）。
    var visibleText: [String]?
    /// 対象の要素がソースコードのどこにあるかの手がかり（ファイル・コンポーネント・セレクタ・経路）。
    /// 依頼者が知っている場合だけ入力する。空なら nil（キーごと省略、`CodeHints`）。
    var codeHints: [CodeHint]?

    init(
        id: String,
        type: AnnotationType,
        mode: ProjectMode,
        targetRect: RectValue?,
        beforeRect: RectValue?,
        afterRect: RectValue?,
        callout: Callout?,
        instruction: String,
        before: String?,
        after: String?,
        priority: AnnotationPriority,
        classification: String?,
        doNotChange: Bool,
        tags: [String],
        status: AnnotationStatus,
        exclusionReason: String? = nil,
        shape: AnnotationShape = .rect,
        pathPoints: [PointValue]? = nil,
        destinationRect: RectValue? = nil,
        destinationAnchor: DestinationAnchor? = nil,
        moveDelta: MoveDelta? = nil,
        constraintReason: ConstraintReason? = nil,
        numericDelta: NumericDelta? = nil,
        behaviorSpec: BehaviorSpec? = nil,
        variantRects: [VariantRect]? = nil,
        variantInstructions: [VariantInstruction]? = nil,
        visibleText: [String]? = nil,
        codeHints: [CodeHint]? = nil
    ) {
        self.id = id
        self.type = type
        self.mode = mode
        self.targetRect = targetRect
        self.beforeRect = beforeRect
        self.afterRect = afterRect
        self.variantRects = variantRects
        self.variantInstructions = variantInstructions
        self.destinationRect = destinationRect
        self.destinationAnchor = destinationAnchor
        self.moveDelta = moveDelta
        self.callout = callout
        self.instruction = instruction
        self.before = before
        self.after = after
        self.priority = priority
        self.classification = classification
        self.doNotChange = doNotChange
        self.constraintReason = constraintReason
        self.numericDelta = numericDelta
        self.behaviorSpec = behaviorSpec
        self.tags = tags
        self.status = status
        self.exclusionReason = exclusionReason
        self.shape = shape
        self.pathPoints = pathPoints
        self.visibleText = VisibleText.normalized(visibleText)
        self.codeHints = CodeHints.normalized(codeHints)
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(String.self, forKey: .id)
        type = try container.decode(AnnotationType.self, forKey: .type)
        mode = try container.decode(ProjectMode.self, forKey: .mode)
        targetRect = try container.decodeIfPresent(RectValue.self, forKey: .targetRect)
        beforeRect = try container.decodeIfPresent(RectValue.self, forKey: .beforeRect)
        afterRect = try container.decodeIfPresent(RectValue.self, forKey: .afterRect)
        variantRects = try container.decodeIfPresent([VariantRect].self, forKey: .variantRects)
        // 空白だけの版別指示は未入力と同じ扱い（エディタの updateVariantInstruction と同じ規約）。
        // 残すと共通の instruction を空文で上書きし、annotations.json に schema が禁じる空文を書き出す。
        variantInstructions = try container.decodeIfPresent([VariantInstruction].self, forKey: .variantInstructions)
            .map { $0.filter { !$0.instruction.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty } }
            .flatMap { $0.isEmpty ? nil : $0 }
        destinationRect = try container.decodeIfPresent(RectValue.self, forKey: .destinationRect)
        destinationAnchor = try container.decodeIfPresent(DestinationAnchor.self, forKey: .destinationAnchor)
        moveDelta = try container.decodeIfPresent(MoveDelta.self, forKey: .moveDelta)
        callout = try container.decodeIfPresent(Callout.self, forKey: .callout)
        instruction = try container.decode(String.self, forKey: .instruction)
        before = try container.decodeIfPresent(String.self, forKey: .before)
        after = try container.decodeIfPresent(String.self, forKey: .after)
        priority = try container.decode(AnnotationPriority.self, forKey: .priority)
        classification = try container.decodeIfPresent(String.self, forKey: .classification)
        doNotChange = try container.decodeIfPresent(Bool.self, forKey: .doNotChange) ?? false
        constraintReason = try container.decodeIfPresent(ConstraintReason.self, forKey: .constraintReason) ?? nil
        numericDelta = try container.decodeIfPresent(NumericDelta.self, forKey: .numericDelta)
        behaviorSpec = try container.decodeIfPresent(BehaviorSpec.self, forKey: .behaviorSpec)
        tags = try container.decodeIfPresent([String].self, forKey: .tags) ?? []
        status = try container.decodeIfPresent(AnnotationStatus.self, forKey: .status) ?? .confirmed
        // 旧版が保存した空白だけの理由は未入力と同じ扱い。nil にしておけば再保存でキーが省かれ schema に適合する。
        exclusionReason = try container.decodeIfPresent(String.self, forKey: .exclusionReason)
            .flatMap { $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : $0 }
        shape = try container.decodeIfPresent(AnnotationShape.self, forKey: .shape) ?? .rect
        pathPoints = try container.decodeIfPresent([PointValue].self, forKey: .pathPoints)
        // 手編集された project.json の空行・前後空白・上限超過は、保存・出力と同じ規則へ正規化する。
        visibleText = VisibleText.normalized(try container.decodeIfPresent([String].self, forKey: .visibleText))
        codeHints = CodeHints.normalized(try container.decodeIfPresent([CodeHint].self, forKey: .codeHints))
    }
}
