import Foundation

/// グローバル（プロジェクト全体）に効くデザイン方向性の指示（docs/spec/14）。
/// ローカル注釈（rect スコープ）とは別レイヤーで、「丸っとモダン化」のような
/// 大域的な意図を、参照スタイル＋トークン差分＋スコープ＋受入基準に構造化する。
/// AI が再デザインするのではなく、コーディングエージェントが実装できるブリーフへコンパイルする。

/// グローバル指示の種類。
enum DirectiveType: String, Codable, CaseIterable {
    case modernize
    case restyle
    case rebrand
    case densityChange
    case accessibilityUplift
    case darkMode
    case custom

    /// UI / instructions.md / annotated.png に出す表示名。`rawValue.capitalized` は複合語の 2 語目以降を
    /// 小文字にする（`densityChange` → "Densitychange"）ため使わない。annotations.json は rawValue のまま。
    var displayName: String {
        switch self {
        case .modernize:           return "Modernize"
        case .restyle:             return "Restyle"
        case .rebrand:             return "Rebrand"
        case .densityChange:       return "Density Change"
        case .accessibilityUplift: return "Accessibility Uplift"
        case .darkMode:            return "Dark Mode"
        case .custom:              return "Custom"
        }
    }
}

/// 参照デザインスタイルのプリセット（docs/spec/14 カタログ）。
/// 各 case は組み込みレジストリ（displayName / character / tokenSignature / a11yCaution）を持ち、
/// エクスポート時にキャラクターとトークン署名を出力できる。
enum DesignStylePreset: String, Codable, CaseIterable {
    // A. プラットフォーム公式言語
    case liquidGlass
    case material3Expressive
    case fluent2
    // B. プロダクト / SaaS リファレンス
    case linear
    case geist
    case shadcnNeutral
    case stripeClean
    case notionWarm
    // C. 美的スタイル（ムーブメント）
    case neoBrutalism
    case glassmorphism
    case claymorphism
    case bentoDashboard
    case neumorphism
    // D. 機能ドリブン
    case accessibleFirst
    case proDense
    // 参照画像＋明示トークンのみ（プリセットなし）
    case custom

    /// トークン署名の1項目（順序を保持するため辞書ではなく配列で持つ）。
    struct TokenSignatureEntry: Codable, Equatable {
        var token: String
        var value: String
    }

    /// UI / 出力用の表示名。
    var displayName: String {
        switch self {
        case .liquidGlass:         return "iOS 26 Liquid Glass"
        case .material3Expressive: return "Material 3 Expressive"
        case .fluent2:             return "Microsoft Fluent 2"
        case .linear:              return "Linear-style"
        case .geist:               return "Vercel / Geist"
        case .shadcnNeutral:       return "shadcn/ui neutral"
        case .stripeClean:         return "Stripe-like"
        case .notionWarm:          return "Notion-like"
        case .neoBrutalism:        return "Neo-brutalism"
        case .glassmorphism:       return "Glassmorphism"
        case .claymorphism:        return "Claymorphism"
        case .bentoDashboard:      return "Bento grid dashboard"
        case .neumorphism:         return "Soft UI (Neumorphism)"
        case .accessibleFirst:     return "Accessibility-first"
        case .proDense:            return "Data-dense pro tool"
        case .custom:              return "Custom"
        }
    }

    /// LLM 向けの一行キャラクター記述（英語）。
    var character: String {
        switch self {
        case .liquidGlass:         return "Translucent surfaces, depth, and soft edges; light vibrancy over neutral backgrounds."
        case .material3Expressive: return "Dynamic color, large and expressive shapes, springy emphasized motion."
        case .fluent2:             return "Acrylic texture with subtle depth; calm neutral surfaces with a single accent."
        case .linear:              return "Dark-first, minimal, information-dense; keyboard-driven with restrained micro-gradients."
        case .geist:               return "High-contrast neutral, sharp edges, monospace accents; near-zero decoration."
        case .shadcnNeutral:       return "Sensible accessible defaults: neutral scale, subtle borders, soft shadows."
        case .stripeClean:         return "Professional and trustworthy; generous spacing, soft shadows, faint gradients."
        case .notionWarm:          return "Content-first with low chrome; warm gray neutrals and readability-first type."
        case .neoBrutalism:        return "Thick black borders, bold saturated primaries, flat surfaces, oversized headings."
        case .glassmorphism:       return "Frosted blur and translucent layers stacked over a vivid background."
        case .claymorphism:        return "Puffy, heavily rounded, friendly; pastel palette with soft dual shadows."
        case .bentoDashboard:      return "Rounded card tiles in a varied bento grid; numeric emphasis, neutral + category colors."
        case .neumorphism:         return "Same-color extruded shapes formed by concave/convex soft shadows."
        case .accessibleFirst:     return "High contrast, large touch targets, clear focus states; WCAG AAA oriented."
        case .proDense:            return "Compact, information-rich pro tooling; functional colors and monospace-heavy type."
        case .custom:              return "No preset character; defined entirely by a reference image and explicit token intents."
        }
    }

    /// 低コントラストになりやすいスタイルへの a11y 注意（出力・診断で警告する）。なければ nil。
    var accessibilityCaution: String? {
        switch self {
        case .glassmorphism:
            return "Translucent text/controls easily fall below contrast thresholds — verify WCAG AA on every surface."
        case .neumorphism:
            return "Low-contrast extruded UI is not recommended for primary controls — pair with explicit focus/borders."
        default:
            return nil
        }
    }

    /// プリセットの既定トークン署名。選択時に tokenIntents へプリフィルする土台でもある。
    var tokenSignature: [TokenSignatureEntry] {
        func sig(_ pairs: [(String, String)]) -> [TokenSignatureEntry] {
            pairs.map { TokenSignatureEntry(token: $0.0, value: $0.1) }
        }
        switch self {
        case .liquidGlass:
            return sig([("radius", "large"), ("density", "comfortable"), ("elevation", "translucent + blur, no hard borders"), ("palette", "vivid over neutral"), ("typography", "SF-style large titles"), ("motion", "spring")])
        case .material3Expressive:
            return sig([("radius", "extra-large, asymmetric allowed"), ("density", "standard"), ("elevation", "tonal"), ("palette", "dynamic color (seed-generated)"), ("typography", "Roboto Flex variable"), ("motion", "emphasized easing")])
        case .fluent2:
            return sig([("radius", "medium"), ("density", "standard"), ("elevation", "acrylic / depth"), ("palette", "neutral + accent"), ("typography", "Segoe-style"), ("motion", "subtle")])
        case .linear:
            return sig([("radius", "medium"), ("density", "dense"), ("elevation", "very subtle shadow + micro-gradient"), ("palette", "monochrome + single accent"), ("typography", "tight tracking"), ("motion", "fast, subtle")])
        case .geist:
            return sig([("radius", "small–medium"), ("density", "standard"), ("elevation", "flat + thin border"), ("palette", "pure black/white + minimal color"), ("typography", "Geist Sans / Mono"), ("motion", "minimal")])
        case .shadcnNeutral:
            return sig([("radius", "medium"), ("density", "standard"), ("elevation", "subtle border + soft shadow"), ("palette", "neutral scale + 1 accent"), ("typography", "Inter"), ("motion", "standard")])
        case .stripeClean:
            return sig([("radius", "medium"), ("density", "relaxed"), ("elevation", "soft shadow + faint gradient"), ("palette", "cool neutral + brand"), ("typography", "clear hierarchy"), ("motion", "smooth")])
        case .notionWarm:
            return sig([("radius", "small"), ("density", "comfortable–dense"), ("elevation", "near none"), ("palette", "warm gray"), ("typography", "readability-first"), ("motion", "minimal")])
        case .neoBrutalism:
            return sig([("radius", "0–small"), ("density", "standard"), ("elevation", "hard offset shadow"), ("palette", "high-saturation + black outlines"), ("typography", "extra-bold headings"), ("motion", "snappy")])
        case .glassmorphism:
            return sig([("radius", "large"), ("density", "standard"), ("elevation", "blur + translucent"), ("palette", "background-dependent"), ("typography", "regular"), ("motion", "subtle")])
        case .claymorphism:
            return sig([("radius", "extra-large"), ("density", "relaxed"), ("elevation", "dual soft shadow"), ("palette", "pastel"), ("typography", "rounded sans"), ("motion", "bouncy")])
        case .bentoDashboard:
            return sig([("radius", "large"), ("density", "standard"), ("elevation", "card shadow"), ("palette", "neutral + category colors"), ("typography", "numeric emphasis"), ("motion", "subtle")])
        case .neumorphism:
            return sig([("radius", "large"), ("density", "standard"), ("elevation", "dual concave/convex shadow"), ("palette", "single background tone"), ("typography", "regular"), ("motion", "subtle")])
        case .accessibleFirst:
            return sig([("radius", "any"), ("density", "relaxed"), ("elevation", "explicit borders"), ("palette", "WCAG AAA ratios"), ("typography", "larger body"), ("motion", "reduce-motion aware")])
        case .proDense:
            return sig([("radius", "small"), ("density", "densest"), ("elevation", "flat"), ("palette", "functional colors (red/green)"), ("typography", "monospace-heavy"), ("motion", "minimal")])
        case .custom:
            return []
        }
    }
}

/// 単一のトークン変更意図（例: cornerRadius を increase → 12px）。type を問わず使える。
/// `direction` の推奨語彙: increase / decrease / normalize / soften / modernize / desaturate / set / comfortable / compact。
struct TokenIntent: Codable, Equatable {
    var token: String
    var direction: String
    var target: String?
    var scale: String?
}

/// 参照スタイル指定。プリセット名・参照画像・補足のいずれか（または併用）。
struct ReferenceStyle: Codable, Equatable {
    var named: DesignStylePreset?
    var referenceImageId: String?
    var note: String?
}

/// グローバル指示の適用範囲。
struct DirectiveScope: Codable, Equatable {
    enum Scope: String, Codable {
        case wholeImage
        case region
        case componentClass
    }
    var scope: Scope
    /// scope == region のときの対象矩形。
    var regionRect: RectValue?
    /// scope == componentClass のときの対象（例: "all buttons", "all cards"）。
    var componentClass: String?

    static let wholeImage = DirectiveScope(scope: .wholeImage, regionRect: nil, componentClass: nil)
}

/// プロジェクト全体に効くデザイン方向性指示。`ProjectDocument.directives` に格納する。
struct ProjectDirective: Codable, Identifiable, Equatable {
    var id: String
    var type: DirectiveType
    var referenceStyle: ReferenceStyle?
    var tokenIntents: [TokenIntent]
    /// 適用範囲。既定は画像全体。
    var appliesTo: DirectiveScope
    /// 除外する注釈 ID（通常は constraint / doNotChange 注釈）。大域変更から守る。
    var excludes: [String]
    /// 自由文の「やってはいけないこと」。
    var doNot: [String]
    /// 受入基準（LLM が完了判定でき、Conformance 検証にも使える）。
    var acceptanceCriteria: [String]
    var priority: AnnotationPriority
    var note: String?

    init(
        id: String,
        type: DirectiveType,
        referenceStyle: ReferenceStyle? = nil,
        tokenIntents: [TokenIntent] = [],
        appliesTo: DirectiveScope = .wholeImage,
        excludes: [String] = [],
        doNot: [String] = [],
        acceptanceCriteria: [String] = [],
        priority: AnnotationPriority = .medium,
        note: String? = nil
    ) {
        self.id = id
        self.type = type
        self.referenceStyle = referenceStyle
        self.tokenIntents = tokenIntents
        self.appliesTo = appliesTo
        self.excludes = excludes
        self.doNot = doNot
        self.acceptanceCriteria = acceptanceCriteria
        self.priority = priority
        self.note = note
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        type = try c.decode(DirectiveType.self, forKey: .type)
        referenceStyle = try c.decodeIfPresent(ReferenceStyle.self, forKey: .referenceStyle)
        tokenIntents = try c.decodeIfPresent([TokenIntent].self, forKey: .tokenIntents) ?? []
        appliesTo = try c.decodeIfPresent(DirectiveScope.self, forKey: .appliesTo) ?? .wholeImage
        excludes = try c.decodeIfPresent([String].self, forKey: .excludes) ?? []
        doNot = try c.decodeIfPresent([String].self, forKey: .doNot) ?? []
        acceptanceCriteria = try c.decodeIfPresent([String].self, forKey: .acceptanceCriteria) ?? []
        priority = try c.decodeIfPresent(AnnotationPriority.self, forKey: .priority) ?? .medium
        note = try c.decodeIfPresent(String.self, forKey: .note)
    }
}
