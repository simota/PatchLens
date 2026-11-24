import Foundation

/// エージェントの「ID ごとの報告」を、書き出した契約（instructions.md の `## When you are done`）と
/// 照合する（docs/spec/23）。
///
/// instructions.md はエージェントに「A1, A2: 何を変えたか、または変えなかった理由」「A3: 触れていないことの確認」を
/// ID ごとに報告するよう求める。この型はその返答の本文を読み、
///
/// - 契約のどの ID に報告があり、どれが抜けているか
/// - 変更禁止の ID を「変えた」と報告していないか
/// - 契約にない ID（存在しない番号や、除外・要作業の注釈）に触れていないか
/// - Conformance Pass の判定（`ProjectDocument.verdicts`）と報告が食い違っていないか
///
/// を決定的に列挙し、エージェントへ返す確認文を作る。報告の真偽や実装の合否は判定しない。
/// 文の分類は語の一致による推定で、読めない行は `.unclear` に倒す（人間が原文を確認する前提）。
/// 入力の報告文・プロジェクトは変更しない。
struct AgentReportCheck: Equatable {

    // MARK: - Contract

    /// 報告を求めた項目の役割。instructions.md の結びと同じ線引き。
    enum Role: String, Codable, Equatable {
        /// 変更依頼（confirmed・doNotChange でない・note でない注釈）。
        case change
        /// 画像間の対応（Correspondence）。変更依頼と同じく「何をしたか」を求める。
        case correspondence
        /// 変更禁止（confirmed・doNotChange の注釈）。「触れていない」ことの確認を求める。
        case constraint
    }

    /// 報告から読み取った、1 項目についての主張。
    enum Claim: String, Codable, Equatable {
        /// 報告に現れない。
        case missing
        /// 変更した・対応したと読める。
        case changed
        /// 変更しなかった・触れていない・見送ったと読める。
        case unchanged
        /// ID は出てくるが、変えたか変えていないかを語から読み取れない。
        case unclear
        /// 同じ ID について、変えた／変えていないの両方が書かれている。
        case conflicting
    }

    /// 注意が必要な理由。1 項目に複数付くことがある。
    enum Issue: String, Codable, Equatable, CaseIterable {
        /// 契約の項目に報告がない。
        case notReported
        /// 変更依頼を変更しなかったと報告している（理由の確認、または対応の依頼が必要）。
        case reportedNotDone
        /// 変更禁止の項目を変更したと報告している。
        case protectedAreaReportedChanged
        /// 報告から変えたかどうかを読み取れない。
        case claimUnclear
        /// 同じ項目について食い違う報告がある。
        case conflictingClaims
        /// 「変えた」と報告したが、Conformance Pass は領域が変わっていない（violated）と判定した。
        case verificationDisagreesChanged
        /// 「触れていない」と報告したが、Conformance Pass は変更禁止の領域が変わった（violated）と判定した。
        case verificationDisagreesUntouched
    }

    /// 契約の 1 項目の照合結果。
    struct Item: Equatable, Identifiable {
        /// 表示ラベル（`A1`）または Correspondence の ID（`C1`）。報告文で使われる名前。
        var label: String
        var role: Role
        var claim: Claim
        /// この項目に触れた報告の行（1 始まりの行番号と、前後の空白を除いた本文）。
        var evidence: [Evidence]
        /// Conformance Pass の判定（現在のラウンドにあれば）。Correspondence には付かない。
        var verdict: Verdict?
        var issues: [Issue]

        var id: String { label }
        var needsAttention: Bool { !issues.isEmpty }
    }

    struct Evidence: Equatable {
        var line: Int
        var text: String
    }

    /// 報告に現れたが、契約の項目ではない ID。
    struct StrayReference: Equatable, Identifiable {
        enum Kind: String, Codable, Equatable {
            /// プロジェクトにない番号（存在しない注釈・対応）。
            case unknown
            /// プロジェクトにはあるが、書き出しの契約に含まれない（Needs work / Excluded / note）。
            case notInContract
        }

        var label: String
        var kind: Kind
        var evidence: [Evidence]

        var id: String { label }
    }

    var items: [Item]
    var strayReferences: [StrayReference]
    /// 報告文を読んだ行数（空行を含む）。
    var lineCount: Int

    // MARK: - Limits

    /// 報告文の上限（UTF-8）。チャットの返答を貼る用途には十分で、巨大な貼り付けで画面を固めない。
    static let maximumReportBytes = 1_048_576
    /// 1 項目に保持する根拠行の上限と、1 行の表示上限（Unicode scalar）。
    static let maximumEvidencePerItem = 5
    static let maximumEvidenceLength = 240

    enum CheckError: Error, Equatable {
        case emptyReport
        case reportTooLarge(bytes: Int)
        case nothingToReport

        var message: String {
            switch self {
            case .emptyReport:
                return "The report is empty. Paste the agent's reply, then check again."
            case .reportTooLarge(let bytes):
                return "The report is larger than \(AgentReportCheck.maximumReportBytes) bytes (\(bytes) bytes read). Check a shorter part of the reply."
            case .nothingToReport:
                return "This project asks for no report: it has no included changes, correspondences or Do Not Change areas."
            }
        }
    }

    // MARK: - Summary

    var reportedCount: Int { items.filter { $0.claim != .missing }.count }
    var attentionItems: [Item] { items.filter(\.needsAttention) }
    /// 注意が必要な項目、または契約外の参照があるか。CLI の終了コードと画面の見出しに使う。
    var needsAttention: Bool { !attentionItems.isEmpty || !strayReferences.isEmpty }

    func count(of issue: Issue) -> Int {
        items.filter { $0.issues.contains(issue) }.count
    }

    /// 例: "5 of 6 items reported · 2 need attention · 1 reference outside the contract"
    var summary: String {
        var parts = ["\(reportedCount) of \(items.count) item\(items.count == 1 ? "" : "s") reported"]
        let attention = attentionItems.count
        parts.append(attention == 0 ? "nothing needs attention" : "\(attention) need\(attention == 1 ? "s" : "") attention")
        if !strayReferences.isEmpty {
            let count = strayReferences.count
            parts.append("\(count) reference\(count == 1 ? "" : "s") outside the contract")
        }
        return parts.joined(separator: " · ")
    }
}

// MARK: - Checking

extension AgentReportCheck {

    /// 契約（書き出しが報告を求める項目）を現在のプロジェクトから組み立て、報告文と照合する。
    /// 表示ラベルは現在の並び順から導出する。書き出し後に並べ替えた場合、エージェントが受け取った番号と
    /// 食い違うため、書き出した時点の並びのまま照合すること（docs/spec/23）。
    static func check(report: String, project: ProjectDocument) throws -> AgentReportCheck {
        let bytes = report.utf8.count
        guard bytes <= maximumReportBytes else { throw CheckError.reportTooLarge(bytes: bytes) }
        guard !report.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw CheckError.emptyReport }

        let contract = contractItems(of: project)
        guard !contract.isEmpty else { throw CheckError.nothingToReport }

        let lines = splitLines(report)
        let contractLabels = Set(contract.map(\.label))
        let allAnnotationLabels = Set(project.annotationDisplayLabels.values)
        let allCorrespondenceIDs = Set(project.correspondences.map(\.id))

        // label → 言及した行（行番号, 本文, 行の主張）
        var mentions: [String: [(evidence: Evidence, statement: Statement)]] = [:]
        var strayOrder: [String] = []
        for (index, rawLine) in lines.enumerated() {
            let labels = referencedLabels(in: rawLine)
            guard !labels.isEmpty else { continue }
            let text = clipped(rawLine.trimmingCharacters(in: .whitespaces))
            let statement = classify(rawLine)
            for label in labels {
                if mentions[label] == nil, !contractLabels.contains(label) { strayOrder.append(label) }
                mentions[label, default: []].append((Evidence(line: index + 1, text: text), statement))
            }
        }

        let verdicts = verdictsByLabel(project)
        let items = contract.map { entry -> Item in
            let found = mentions[entry.label] ?? []
            let claim = resolveClaim(role: entry.role, statements: found.map(\.statement))
            let verdict = entry.role == .correspondence ? nil : verdicts[entry.label]
            return Item(
                label: entry.label,
                role: entry.role,
                claim: claim,
                evidence: Array(found.map(\.evidence).prefix(maximumEvidencePerItem)),
                verdict: verdict,
                issues: issues(role: entry.role, claim: claim, verdict: verdict)
            )
        }

        let strays = strayOrder.map { label -> StrayReference in
            let known = allAnnotationLabels.contains(label) || allCorrespondenceIDs.contains(label)
            return StrayReference(
                label: label,
                kind: known ? .notInContract : .unknown,
                evidence: Array((mentions[label] ?? []).map(\.evidence).prefix(maximumEvidencePerItem))
            )
        }

        return AgentReportCheck(items: items, strayReferences: strays, lineCount: lines.count)
    }

    /// instructions.md の `## When you are done` と同じ項目・同じ順序（変更は優先度順、対応、変更禁止）。
    static func contractItems(of project: ProjectDocument) -> [(label: String, role: Role)] {
        let labels = project.annotationDisplayLabels
        let confirmed = project.annotations.filter { $0.status == .confirmed }
        let changes = MarkdownRenderer.sortedChangeAnnotations(confirmed.filter { !$0.doNotChange && $0.type != .note })
            .map { (label: labels[$0.id] ?? $0.id, role: Role.change) }
        let correspondences = project.correspondences.map { (label: $0.id, role: Role.correspondence) }
        let constraints = confirmed.filter(\.doNotChange)
            .map { (label: labels[$0.id] ?? $0.id, role: Role.constraint) }
        return changes + correspondences + constraints
    }

    /// 現在のラウンドの verdict を表示ラベルで引く（verdict は内部 ID を持つ）。
    private static func verdictsByLabel(_ project: ProjectDocument) -> [String: Verdict] {
        let labels = project.annotationDisplayLabels
        var map: [String: Verdict] = [:]
        for verdict in project.verdicts {
            guard let label = labels[verdict.annotationID] else { continue }
            map[label] = verdict.verdict
        }
        return map
    }

    private static func issues(role: Role, claim: Claim, verdict: Verdict?) -> [Issue] {
        var result: [Issue] = []
        switch claim {
        case .missing: result.append(.notReported)
        case .unclear: result.append(.claimUnclear)
        case .conflicting: result.append(.conflictingClaims)
        case .changed:
            if role == .constraint { result.append(.protectedAreaReportedChanged) }
        case .unchanged:
            if role != .constraint { result.append(.reportedNotDone) }
        }
        // 判定との食い違いは、主張がはっきりしている場合だけ挙げる（violated は「期待に反した」の意味で、
        // 変更依頼なら領域が変わっていない、変更禁止なら領域が変わった）。unclear は根拠にしない。
        if verdict == .violated {
            if role == .change, claim == .changed { result.append(.verificationDisagreesChanged) }
            if role == .constraint, claim == .unchanged { result.append(.verificationDisagreesUntouched) }
        }
        return result
    }
}

// MARK: - Reading the report

extension AgentReportCheck {

    /// 1 行の主張。
    enum Statement: Equatable {
        case changed
        case unchanged
        case unclear
    }

    /// 行が触れた ID（重複なし、出現順）。`A1`〜`A9999` と `C1`〜`C9999` を、前後が英数字・`#`・`_` でない位置で拾う
    /// （`#A1B2C3` や `a11y`、`A1x` を ID と読まない）。`A1-A3` / `A1–A3` / `A1..A3` のような同じ接頭辞の範囲は
    /// 間の番号も含める（範囲は 200 件まで。それより広い範囲は両端だけを読む）。
    static func referencedLabels(in line: String) -> [String] {
        let scalars = Array(line.unicodeScalars)
        var found: [(prefix: Character, number: Int, start: Int, end: Int)] = []
        var index = 0
        while index < scalars.count {
            let scalar = scalars[index]
            guard scalar == "A" || scalar == "C",
                  index == 0 || !isIdentifierScalar(scalars[index - 1]) else {
                index += 1
                continue
            }
            var end = index + 1
            while end < scalars.count, isDigit(scalars[end]), end - index <= 4 { end += 1 }
            let digitCount = end - index - 1
            let followedByIdentifier = end < scalars.count && isIdentifierScalar(scalars[end])
            if digitCount >= 1, digitCount <= 4, !followedByIdentifier,
               scalars[index + 1] != "0",
               let number = Int(String(String.UnicodeScalarView(scalars[(index + 1)..<end]))) {
                found.append((Character(scalar), number, index, end))
                index = end
            } else {
                index += 1
            }
        }

        var labels: [String] = []
        var seen = Set<String>()
        func add(_ label: String) {
            if seen.insert(label).inserted { labels.append(label) }
        }
        var position = 0
        while position < found.count {
            let current = found[position]
            if position + 1 < found.count {
                let next = found[position + 1]
                let between = String(String.UnicodeScalarView(scalars[current.end..<next.start]))
                    .trimmingCharacters(in: .whitespaces)
                if next.prefix == current.prefix, rangeSeparators.contains(between),
                   next.number > current.number, next.number - current.number <= 200 {
                    for number in current.number...next.number { add("\(current.prefix)\(number)") }
                    position += 2
                    continue
                }
            }
            add("\(current.prefix)\(current.number)")
            position += 1
        }
        return labels
    }

    private static let rangeSeparators: Set<String> = ["-", "–", "—", "..", "...", "〜", "~", "to", "through"]

    private static func isDigit(_ scalar: Unicode.Scalar) -> Bool {
        scalar.value >= 0x30 && scalar.value <= 0x39
    }

    private static func isIdentifierScalar(_ scalar: Unicode.Scalar) -> Bool {
        scalar == "#" || scalar == "_" || CharacterSet.alphanumerics.contains(scalar)
    }

    /// 1 行を「変えた／変えていない／不明」に分類する。コードスパンを除いた文を小文字で照合する。
    ///
    /// - 強い否定（"did not change"、"skipped"、"unchanged" など）は主張そのものを打ち消す。照合した語は
    ///   文から取り除いてから「変えた」の語を探す（"did not change" の "change" を数えない）。
    /// - 弱い保持（"kept"、"preserved"、"維持" など）は「幅は保ったまま余白を広げた」のような副次的な説明に
    ///   よく現れるため、「変えた」の語が無い行だけで「変えていない」とみなす。
    /// - 強い否定と「変えた」の両方がある行は、どちらとも決めず `.unclear` にする。
    static func classify(_ line: String) -> Statement {
        var text = normalizedStatement(line)
        let strong = removeMatches(of: strongUnchangedPhrases, from: &text)
        let weak = removeMatches(of: weakUnchangedPhrases, from: &text)
        let changed = changedPhrases.contains(where: { text.contains($0) })
        switch (strong, changed) {
        case (true, true): return .unclear
        case (true, false): return .unchanged
        case (false, true): return .changed
        case (false, false): return weak ? .unchanged : .unclear
        }
    }

    /// 長い表現から順に取り除く（"did not change" を " did not " より先に照合する）。何か取り除いたら true。
    private static func removeMatches(of phrases: [String], from text: inout String) -> Bool {
        var matched = false
        for phrase in phrases where text.contains(phrase) {
            matched = true
            if phrase.hasPrefix(" ") {
                // 英語の語の区切りに使う前後の空白は 1 つ残す（隣の語の照合を妨げない）。
                text = text.replacingOccurrences(of: phrase, with: " ")
            } else {
                // 日本語は直前の漢字・カタカナの語幹ごと取り除く（「修正していません」の「修正」を
                // 「変えた」と数えない）。
                let pattern = "[\\p{Han}\\p{Katakana}ー]*" + NSRegularExpression.escapedPattern(for: phrase)
                text = text.replacingOccurrences(of: pattern, with: " ", options: .regularExpression)
            }
        }
        return matched
    }

    /// 小文字化し、コードスパン（`` `...` ``）の中身を落とし、記号を空白に寄せる。
    /// コード中の `unchanged` などの語で主張を誤読しないため。
    private static func normalizedStatement(_ line: String) -> String {
        var result = ""
        var inCode = false
        for character in line {
            if character == "`" { inCode.toggle(); result.append(" "); continue }
            if !inCode { result.append(character) }
        }
        let lowered = result.lowercased()
            .replacingOccurrences(of: "’", with: "'")
            .replacingOccurrences(of: "‘", with: "'")
        let spaced = String(lowered.map { $0.isLetter || $0.isNumber || $0 == "'" ? $0 : " " })
        return " " + spaced.split(separator: " ").joined(separator: " ") + " "
    }

    /// 変えていない・見送った・触れていないことを示す表現（長い順に照合）。英語は前後の空白で語単位に照合する。
    private static let strongUnchangedPhrases: [String] = [
        " did not change ", " didn't change ", " did not modify ", " didn't modify ", " did not touch ",
        " didn't touch ", " not implemented ", " not changed ", " not modified ", " not touched ", " not applied ",
        " out of scope ", " no changes ", " no change ", " not done ", " left as is ", " left as it was ",
        " left alone ", " unchanged ", " untouched ", " could not ", " couldn't ", " postponed ", " deferred ",
        " skipped ", " blocked ", " did not ", " didn't ", " cannot ", " can't ", " unable ", " won't ", " skip ",
        " todo ",
        "手を加えていません", "手を加えていない", "できませんでした", "対応していません", "対応していない",
        "変更していません", "変更していない", "変えていません", "変えていない", "触れていません", "触れていない",
        "触っていません", "触っていない", "しませんでした", "していません", "していない", "しなかった", "できなかった",
        "変更なし", "未変更", "未対応", "未実装", "見送",
    ].sorted { $0.count > $1.count }

    /// 保持を示すが、副次的な説明にも現れる表現。
    private static let weakUnchangedPhrases: [String] = [
        " left it ", " leave it ", " keep it ", " as is ", " preserved ", " intact ", " kept ",
        "そのまま", "維持", "保持",
    ].sorted { $0.count > $1.count }

    /// 変えた・対応したことを示す表現。
    private static let changedPhrases: [String] = [
        " changed ", " change ", " updated ", " update ", " modified ", " implemented ", " implement ", " done ",
        " fixed ", " added ", " removed ", " deleted ", " moved ", " increased ", " decreased ", " reduced ",
        " enlarged ", " shrank ", " resized ", " renamed ", " replaced ", " restyled ", " aligned ", " adjusted ",
        " applied ", " set ", " made ", " converted ", " rewrote ", " reworded ", " matched ",
        " completed ", " complete ", " addressed ", " handled ", " refactored ", " swapped ", " wrapped ",
        "変更した", "変更しました", "変えた", "変えました", "修正", "実装", "対応した", "対応しました", "対応済",
        "追加", "削除", "移動", "拡大", "縮小", "置き換え", "置換", "調整", "適用", "揃え",
    ]

    /// 1 項目について、言及した各行の主張から結論を出す。
    /// 変えた／変えていないの両方があれば conflicting。片方だけなら、それに不明な行が混じっていてもその主張とする
    /// （見出しだけの行や補足の行は主張を持たないため）。言及がなければ missing。
    private static func resolveClaim(role: Role, statements: [Statement]) -> Claim {
        guard !statements.isEmpty else { return .missing }
        let changed = statements.contains(.changed)
        let unchanged = statements.contains(.unchanged)
        switch (changed, unchanged) {
        case (true, true): return .conflicting
        case (true, false): return .changed
        case (false, true): return .unchanged
        case (false, false): return .unclear
        }
    }

    private static func splitLines(_ text: String) -> [String] {
        text.split(omittingEmptySubsequences: false, whereSeparator: { $0 == "\n" || $0 == "\r\n" || $0 == "\r" })
            .map(String.init)
    }

    private static func clipped(_ text: String) -> String {
        let scalars = text.unicodeScalars
        guard scalars.count > maximumEvidenceLength else { return text }
        return String(String.UnicodeScalarView(scalars.prefix(maximumEvidenceLength))) + "…"
    }
}

// MARK: - Follow-up message

extension AgentReportCheck {

    /// エージェントへ返す確認文（英語。instructions.md と同じ言語規則）。注意が必要な項目だけを挙げ、
    /// 何をしてほしいかを 1 項目 1 行で書く。結果は約束しない。注意点がなければ nil。
    func followUpMessage() -> String? {
        guard needsAttention else { return nil }
        var lines = ["Thanks for the report. Some items in the UI change contract need a follow-up:"]
        for item in attentionItems {
            for issue in item.issues {
                lines.append("- \(item.label): \(Self.request(for: issue, role: item.role))")
            }
        }
        for stray in strayReferences {
            switch stray.kind {
            case .unknown:
                lines.append("- \(stray.label): this ID is not in the contract. Do not act on it; check which ID you meant.")
            case .notInContract:
                lines.append("- \(stray.label): this item was not part of the requested changes. Revert any change you made for it.")
            }
        }
        let protected = items.filter { $0.role == .constraint }.map(\.label)
        if !protected.isEmpty {
            lines.append("Keep \(protected.joined(separator: ", ")) unchanged.")
        }
        lines.append("Report back by ID again for the items above.")
        return lines.joined(separator: "\n")
    }

    private static func request(for issue: Issue, role: Role) -> String {
        switch issue {
        case .notReported:
            return role == .constraint
                ? "not reported. Confirm it is untouched."
                : "not reported. Tell me what you changed, or why you left it unchanged."
        case .reportedNotDone:
            return "you reported leaving this unchanged. Apply it, or explain what blocks it."
        case .protectedAreaReportedChanged:
            return "this area must not change, but your report says it changed. Restore it to how it was."
        case .claimUnclear:
            return role == .constraint
                ? "your report mentions it but does not say whether it is untouched. Confirm it is untouched."
                : "your report mentions it but does not say whether you changed it. State what you changed, or why you left it unchanged."
        case .conflictingClaims:
            return "your report says both that it changed and that it did not. Clarify which is true."
        case .verificationDisagreesChanged:
            return "a screenshot check found this area still unchanged. Check the change again."
        case .verificationDisagreesUntouched:
            return "a screenshot check found this protected area changed. Check it and restore it if it changed."
        }
    }
}

// MARK: - Labels for display

extension AgentReportCheck.Role {
    var displayName: String {
        switch self {
        case .change: return "Change"
        case .correspondence: return "Correspondence"
        case .constraint: return "Do Not Change"
        }
    }
}

extension AgentReportCheck.Claim {
    var displayName: String {
        switch self {
        case .missing: return "Not reported"
        case .changed: return "Reported changed"
        case .unchanged: return "Reported unchanged"
        case .unclear: return "Mentioned, unclear"
        case .conflicting: return "Conflicting"
        }
    }
}

extension AgentReportCheck.Issue {
    var displayName: String {
        switch self {
        case .notReported: return "Not reported"
        case .reportedNotDone: return "Reported not done"
        case .protectedAreaReportedChanged: return "Protected area reported changed"
        case .claimUnclear: return "Claim unclear"
        case .conflictingClaims: return "Conflicting claims"
        case .verificationDisagreesChanged: return "Screenshot check: still unchanged"
        case .verificationDisagreesUntouched: return "Screenshot check: protected area changed"
        }
    }
}
