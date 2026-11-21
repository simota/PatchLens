import Foundation

/// 対象の要素がソースコードのどこにあるかを、依頼者が知っている範囲で渡す手がかり（docs/spec/07）。
///
/// 画像の座標と「画面上の文字」だけでは、エージェントはコードを検索して対象を推定するしかない。
/// 依頼者がファイル・コンポーネント・セレクタ・画面の経路を知っている場合、それを自由文に混ぜず
/// 構造化して渡すことで、同じ見た目の別コンポーネントを直す危険を減らす。指示ではなく所在の手がかりで、
/// 値は入力されたとおりに保つ（言い換え・大文字小文字の変更をしない）。
struct CodeHint: Codable, Equatable, Hashable {
    enum Kind: String, Codable, CaseIterable {
        /// ソースファイルのパス（リポジトリ相対を推奨。`:行` を付けてもよい）。
        case file
        /// コンポーネント・View・クラスなどの名前。
        case component
        /// CSS セレクタ、test id、accessibility identifier など、要素を選ぶ式。
        case selector
        /// 画面の経路（URL パス、deep link、画面遷移名）。
        case route

        /// instructions.md / Inspector の入力で使う接頭辞（rawValue と同じ英小文字）。
        var prefix: String { rawValue }
    }

    var kind: Kind
    var value: String
}

/// `codeHints` の正規化と、Inspector の「1 行 = 1 件」入力との相互変換。
enum CodeHints {
    /// 注釈 1 件（またはプロジェクト）あたりの最大件数。
    static let maxCount = 12
    /// 値の最大長（Unicode コードポイント数。schema の maxLength と同じ数え方）。
    static let maxValueLength = 300

    /// 保存・出力用に正規化する。値の改行・タブなどの制御文字は空白 1 つにし、前後の空白を除く。
    /// 空の値・種類と値が完全に重複する項目を除き、上限を超える分は切り捨てる。何も残らなければ nil。
    static func normalized(_ hints: [CodeHint]?) -> [CodeHint]? {
        guard let hints else { return nil }
        var result: [CodeHint] = []
        var seen = Set<CodeHint>()
        for raw in hints {
            let hint = CodeHint(kind: raw.kind, value: normalizedValue(raw.value))
            guard !hint.value.isEmpty, seen.insert(hint).inserted else { continue }
            result.append(hint)
            if result.count == maxCount { break }
        }
        return result.isEmpty ? nil : result
    }

    // MARK: - Ambiguous targets

    /// 同じ「画面上の文字」を持つ注釈のまとまり（`ambiguous-target` 診断、docs/spec/09）。
    struct AmbiguousGroup: Equatable {
        /// 共通の画面上の文字（正規化済み）。
        var text: [String]
        /// 該当する注釈の ID（入力順）。
        var ids: [String]
        /// まだコード上の手がかりが無い最初の注釈（診断の移動先）。
        var firstWithoutHints: String
    }

    /// 2 件以上が同じ画面上の文字（行の集合が完全一致）を持ち、全件には手がかりが無いまとまりを入力順に返す。
    /// 呼び出し側が対象（確定済みなど）を絞った注釈を渡す。
    static func ambiguousGroups(in annotations: [Annotation]) -> [AmbiguousGroup] {
        var idsByText: [[String]: [String]] = [:]
        var textOrder: [[String]] = []
        var withHints = Set<String>()
        for annotation in annotations {
            guard let text = VisibleText.normalized(annotation.visibleText) else { continue }
            if idsByText[text] == nil { textOrder.append(text) }
            idsByText[text, default: []].append(annotation.id)
            if normalized(annotation.codeHints) != nil { withHints.insert(annotation.id) }
        }
        return textOrder.compactMap { text in
            guard let ids = idsByText[text], ids.count > 1,
                  let first = ids.first(where: { !withHints.contains($0) }) else { return nil }
            return AmbiguousGroup(text: text, ids: ids, firstWithoutHints: first)
        }
    }

    // MARK: - Editor text

    /// Inspector の複数行入力から変換する。各行は `file: src/LoginForm.tsx` のように種類を前置する。
    /// 種類を省いた行は `inferredKind(for:)` で推定する（推定結果は確定後の表示で確認・修正できる）。
    static func hints(fromEditorText text: String) -> [CodeHint]? {
        normalized(text.components(separatedBy: .newlines).compactMap(hint(fromEditorLine:)))
    }

    /// Inspector の複数行入力へ表示する文字列（常に `種類: 値` の形）。
    static func editorText(_ hints: [CodeHint]?) -> String {
        (hints ?? []).map { "\($0.kind.prefix): \($0.value)" }.joined(separator: "\n")
    }

    /// 1 行を解釈する。空行は nil。接頭辞は大文字小文字を区別せず、区切りは最初の `:` だけを見る
    /// （`file: src/a.tsx:42` や `selector: a:hover` の値に含まれる `:` はそのまま残す）。
    /// 長さの上限は接頭辞を外した値にだけ適用する（`selector: ` の分だけ長い値が切られないように）。
    static func hint(fromEditorLine line: String) -> CodeHint? {
        let collapsed = collapsedWhitespace(line)
        guard !collapsed.isEmpty else { return nil }
        if let colon = collapsed.firstIndex(of: ":") {
            let head = collapsed[..<colon].trimmingCharacters(in: .whitespaces).lowercased()
            if let kind = CodeHint.Kind(rawValue: head) {
                let value = truncated(collapsed[collapsed.index(after: colon)...].trimmingCharacters(in: .whitespaces))
                // `file:` だけの行は入力途中。空の手がかりは作らない。
                return value.isEmpty ? nil : CodeHint(kind: kind, value: value)
            }
        }
        let value = truncated(collapsed)
        return CodeHint(kind: inferredKind(for: value), value: value)
    }

    /// 種類を省いた値の推定。確実に決められない値は `selector`（最も制約の緩い「要素を選ぶ式」）にする。
    static func inferredKind(for value: String) -> CodeHint.Kind {
        // URL・deep link（`https://…`、`myapp://settings`）は画面の経路。
        if let scheme = value.range(of: "://"), !value[..<scheme.lowerBound].isEmpty,
           value[..<scheme.lowerBound].allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || "+-.".contains($0)) }) {
            return .route
        }
        let hasWhitespace = value.unicodeScalars.contains { CharacterSet.whitespaces.contains($0) }
        let hasSeparator = value.contains("/") || value.contains("\\")
        if !hasWhitespace {
            if hasSeparator {
                let last = value.split(whereSeparator: { $0 == "/" || $0 == "\\" }).last.map(String.init) ?? ""
                if fileExtension(of: last) != nil { return .file }
                // 拡張子の無いパス: `/settings/profile` は画面の経路、`src/components/Login` はディレクトリ。
                return value.hasPrefix("/") ? .route : .file
            }
            if !value.hasPrefix("."), let ext = fileExtension(of: value), knownFileExtensions.contains(ext) {
                return .file
            }
            if isIdentifierPath(value) { return .component }
        }
        return .selector
    }

    /// 区切り文字の無い値（`LoginForm.tsx`）をファイルとみなす拡張子。`button.primary` のような
    /// セレクタやメンバー参照と区別するため、既知のソース・リソースの拡張子に限る。
    private static let knownFileExtensions: Set<String> = [
        "swift", "m", "mm", "h", "c", "cc", "cpp", "kt", "kts", "java", "js", "jsx", "ts", "tsx", "mjs", "cjs",
        "vue", "svelte", "astro", "html", "htm", "css", "scss", "sass", "less", "styl", "json", "yml", "yaml",
        "xml", "storyboard", "xib", "plist", "strings", "xcstrings", "py", "rb", "erb", "php", "go", "rs",
        "dart", "cs", "cshtml", "razor", "md", "mdx", "ejs", "hbs", "twig", "liquid", "graphql", "gql",
    ]

    /// `name.ext`、`name.ext:12`、`name.ext:12:3`、`name.ext#L12` の拡張子（小文字）。該当しなければ nil。
    private static func fileExtension(of component: String) -> String? {
        var name = Substring(component)
        if let hash = name.firstIndex(of: "#") { name = name[..<hash] }
        // 末尾の `:行` / `:行:列` を外す。
        for _ in 0..<2 {
            guard let colon = name.lastIndex(of: ":") else { break }
            let tail = name[name.index(after: colon)...]
            guard !tail.isEmpty, tail.allSatisfy({ $0.isASCII && $0.isNumber }) else { break }
            name = name[..<colon]
        }
        guard let dot = name.lastIndex(of: "."), dot != name.startIndex else { return nil }
        let ext = name[name.index(after: dot)...]
        guard (1...10).contains(ext.count), ext.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber) }) else {
            return nil
        }
        return ext.lowercased()
    }

    /// `LoginForm`、`Settings.ProfileView`、`$store` のような識別子（`.` 区切り可）。
    private static func isIdentifierPath(_ value: String) -> Bool {
        let parts = value.split(separator: ".", omittingEmptySubsequences: false)
        return !parts.isEmpty && parts.allSatisfy { part in
            guard let first = part.first, first.isLetter || first == "_" || first == "$" else { return false }
            return part.allSatisfy { $0.isLetter || $0.isNumber || $0 == "_" || $0 == "$" }
        }
    }

    private static func normalizedValue(_ raw: String) -> String {
        truncated(collapsedWhitespace(raw))
    }

    /// 改行・タブ・制御文字を空白 1 つにまとめ、前後の空白を除く（長さは変えない）。
    private static func collapsedWhitespace(_ raw: String) -> String {
        var scalars = String.UnicodeScalarView()
        var lastWasSpace = false
        for scalar in raw.unicodeScalars {
            let isSpace = CharacterSet.whitespacesAndNewlines.contains(scalar)
                || CharacterSet.controlCharacters.contains(scalar)
            if isSpace {
                if !lastWasSpace { scalars.append(" ") }
                lastWasSpace = true
            } else {
                scalars.append(scalar)
                lastWasSpace = false
            }
        }
        return String(scalars).trimmingCharacters(in: .whitespaces)
    }

    /// 上限（コードポイント数）を超える分を書記素の境界で切る。
    private static func truncated(_ value: String) -> String {
        guard value.unicodeScalars.count > maxValueLength else { return value }
        // JSON Schema の maxLength はコードポイント数で数える。書記素の途中では切らない。
        var truncated = ""
        var count = 0
        for character in value {
            count += character.unicodeScalars.count
            guard count <= maxValueLength else { break }
            truncated.append(character)
        }
        return truncated.trimmingCharacters(in: .whitespaces)
    }
}
