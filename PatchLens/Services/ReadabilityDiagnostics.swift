import Foundation

/// 書き出し前に「この指示でエージェントは理解できるか」を検査する純粋な診断器（docs/spec/09 LLM Readability Diagnostics）。
/// I/O やレンダリングを一切持たず、モデル（ProjectDocument）だけを入力に取るため単体テストできる。
/// メッセージはエージェント／開発者向けのため英語・短文・actionable とする。
struct ReadabilityDiagnostics {

    /// 診断の重大度。error はデータ整合性の致命的問題、warning は出力品質に直結する問題、info は冗長性など軽微な指摘。
    enum Severity: String, Equatable {
        case error
        case warning
        case info
    }

    /// 単一の診断結果。`annotationID` は注釈/リレーションの ID（特定できない検査では nil）。
    struct Diagnostic: Equatable {
        var severity: Severity
        var code: String
        var message: String
        var annotationID: String?

        /// 仕様が「提案」としか定めていない診断（docs/spec/09: 分割を提案 / ZoomInset 追加を提案）。
        /// 警告として示すが、Export は止めない（docs/spec/03: Zoom Inset を必須ステップにしない）。
        static let advisoryCodes: Set<String> = ["missing-zoom", "too-many-annotations"]

        /// Export readiness gate で書き出しを止めるか。info と提案系 warning は止めない。
        var blocksExport: Bool {
            severity != .info && !Self.advisoryCodes.contains(code)
        }
    }

    /// 既存 9 章診断 + config 依存のテキストレイアウト診断（Small Text / Overlapping Callouts, docs/spec/09）
    /// + 人間向け 6 診断（docs/spec/18 §LLM Readability Diagnostics）を合成する公開オーバーロード。
    /// テキストレイアウト診断は human-readable 専用機能ではないため `includeHumanReadable` の値に
    /// 関わらず常に評価する。`config.includeHumanReadable=false` のときは人間向け 6 診断だけが
    /// 追加されない（= 1-arg `run(on:)` と完全同一ではなくなり得る。テキストレイアウト診断がどちらも
    /// 発火しない config では従来どおり 1-arg と同一集合になる）。
    func run(on project: ProjectDocument, config: ExportConfig) -> [Diagnostic] {
        let base = run(on: project) + runTextLayoutDiagnostics(on: project, config: config)
        guard config.includeHumanReadable else { return sortDiagnostics(base) }
        let humanReadable = runHumanReadable(on: project, config: config)
        // 並び順は run(on:) と同じ規約に合わせて再ソートする（warning → info、ID 昇順）。
        return sortDiagnostics(base + humanReadable)
    }

    /// `run(on:)` 末尾のソートロジックを公開オーバーロードでも再利用するための共通化。
    private func sortDiagnostics(_ diagnostics: [Diagnostic]) -> [Diagnostic] {
        diagnostics.sorted { lhs, rhs in
            if lhs.severity != rhs.severity {
                return severityRank(lhs.severity) < severityRank(rhs.severity)
            }
            let lid = lhs.annotationID ?? "", rid = rhs.annotationID ?? ""
            if lid != rid { return lid < rid }
            return lhs.code < rhs.code
        }
    }

    /// プロジェクトを検査し、診断結果を返す。
    /// 並び順: warning を info より先に、その中では注釈/リレーション ID 昇順で安定化する。
    func run(on project: ProjectDocument) -> [Diagnostic] {
        var diagnostics: [Diagnostic] = []

        // 確定済み注釈の ID 集合（dangling 検査と relation 出力条件に合わせる）。
        let confirmedAnnotations = project.annotations.filter { $0.status == .confirmed }
        let confirmedIDs = Set(confirmedAnnotations.map { $0.id })
        // 注釈の内部 ID → 表示ラベル（配列順 A1..An）。user-facing message にはラベルを埋め込む。
        // `Diagnostic.annotationID`（ナビゲーション用キー）は内部 ID のまま維持する。
        let labels = project.annotationDisplayLabels
        func label(_ id: String) -> String { labels[id] ?? id }

        // 1. empty-instruction: 確定済み注釈に指示文が無い。doNotChange も対象にする。
        // 書き出す annotations.json は instruction を非空必須とし（annotation.schema.json のルート）、
        // 保護領域でも Markdown の "Do not change" 行が空になり、何を保つかが伝わらないため。
        for annotation in confirmedAnnotations {
            if annotation.instruction.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                let message = annotation.doNotChange
                    ? "\(label(annotation.id)): protected area has no description — say what must stay unchanged."
                    : "\(label(annotation.id)): change has no instruction text — the agent won't know what to do."
                diagnostics.append(Diagnostic(
                    severity: .warning,
                    code: "empty-instruction",
                    message: message,
                    annotationID: annotation.id
                ))
            }
        }

        // 3. dangling-relation: from/to が確定済み注釈でない relation は出力から落ちる。
        for relation in project.relations {
            let missing = !confirmedIDs.contains(relation.from) ? relation.from
                : !confirmedIDs.contains(relation.to) ? relation.to
                : nil
            if let missing {
                diagnostics.append(Diagnostic(
                    severity: .warning,
                    code: "dangling-relation",
                    message: "\(relation.id) references \(label(missing)) which isn't a confirmed annotation — it will be dropped from output.",
                    annotationID: relation.id
                ))
            }
        }

        // 4. orphan-annotation: 確定済みなのに空間アンカー（target/before/after/variantRects）がどれも無い。
        // variants モードでは variantRects があれば空間アンカーがあるとみなす。
        for annotation in confirmedAnnotations
        where annotation.targetRect == nil && annotation.beforeRect == nil && annotation.afterRect == nil
           && (annotation.variantRects == nil || annotation.variantRects!.isEmpty) {
            diagnostics.append(Diagnostic(
                severity: .warning,
                code: "orphan-annotation",
                message: "\(label(annotation.id)) has no region — the agent can't locate it on the image.",
                annotationID: annotation.id
            ))
        }

        // 5. type-required-field: 注釈 type に必須の構造化フィールドが欠落している。
        for annotation in confirmedAnnotations {
            var missingField: String? = nil
            switch annotation.type {
            case .move:
                if annotation.destinationRect == nil && annotation.destinationAnchor == nil {
                    missingField = "\(label(annotation.id)): move has no destination — add destinationRect or destinationAnchor so the agent knows where to move it."
                }
            case .copy, .replace:
                // 空白だけのテキストは出力で伝わる内容がないため、behavior の action と同じく欠落扱い。
                let beforeEmpty = (annotation.before ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                let afterEmpty  = (annotation.after ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                if beforeEmpty && afterEmpty {
                    missingField = "\(label(annotation.id)): \(annotation.type.rawValue) has neither before nor after text — add at least one so the agent knows what changes."
                }
            case .behavior:
                // Inspector は trigger だけ先に選ぶと空の action で behaviorSpec を作るため、空 action も欠落扱いにする。
                if (annotation.behaviorSpec?.action.trimmingCharacters(in: .whitespacesAndNewlines) ?? "").isEmpty {
                    missingField = "\(label(annotation.id)): behavior has no behaviorSpec — add trigger/condition/action so the agent knows the intended interaction."
                }
            case .constraint:
                if !annotation.doNotChange {
                    missingField = "\(label(annotation.id)): type is constraint but doNotChange is false — set doNotChange=true or change the type."
                }
            default:
                break
            }
            if let msg = missingField {
                diagnostics.append(Diagnostic(
                    severity: .warning,
                    code: "type-required-field",
                    message: msg,
                    annotationID: annotation.id
                ))
            }
        }

        // 6. constraint-conflict: doNotChange=true の領域が、別の confirmed change 注釈の領域と重複。
        // モード対応: 同じ画像座標系に属する rect 同士のみ比較する
        // （single=targetRect、beforeAfter=beforeRect/afterRect を side ごとに、
        //  variants=同一 variantKey の variantRects 同士。別画像の rect 比較は無意味なので行わない）。
        // 座標空間は target / before / after と variantKey ごとの variantRects。同じ variantKey の
        // rect が複数あれば最後の 1 つがその空間の rect になる（後勝ち、RegionSpaces）。
        // 制約 × 変更の全ペアを調べるため、ペアごとに空間→rect の辞書を作らず、注釈全体も
        // 複製しない（ID と rect だけの値を ID 昇順に並べて比べる）。
        // 決定的列挙のため (constraint.id, change.id) を ID 昇順で安定化する。
        let sortedConstraints = confirmedAnnotations.lazy.filter { $0.doNotChange }
            .map(RegionSpaces.init).sorted { $0.id < $1.id }
        let sortedChanges = confirmedAnnotations.lazy.filter { !$0.doNotChange }
            .map(RegionSpaces.init).sorted { $0.id < $1.id }
        for constraint in sortedConstraints {
            guard constraint.hasAnyRect else { continue }
            for change in sortedChanges {
                // いずれかの共通座標空間で重なれば 1 件として報告する（ペアごとに最大 1 診断）。
                let conflicts = constraint.overlapsInSharedSpace(with: change)
                if conflicts {
                    diagnostics.append(Diagnostic(
                        severity: .warning,
                        code: "constraint-conflict",
                        message: "\(label(constraint.id)) (do-not-change) overlaps change \(label(change.id)) — contradictory instruction.",
                        annotationID: constraint.id
                    ))
                }
            }
        }

        // 7. too-many-annotations: 確定済み注釈が 1 枚の画像につき 10 個を超える（docs/spec/09 §LLM Readability Diagnostics）。
        // doNotChange を含む全 confirmed 注釈を対象とする。
        let tooManyThreshold = 10
        if confirmedAnnotations.count > tooManyThreshold {
            diagnostics.append(Diagnostic(
                severity: .warning,
                code: "too-many-annotations",
                message: "\(confirmedAnnotations.count) confirmed annotations on a single image (threshold: \(tooManyThreshold)) — consider splitting into multiple export packages so the agent can focus.",
                annotationID: nil
            ))
        }

        // 8. missing-zoom: 確定済み注釈の対象領域が小さいのに ZoomInset が紐付いていない（docs/spec/09 §LLM Readability Diagnostics）。
        // "小さい" の定義: Image Coordinate で width または height が 100px 未満。
        // スペックは閾値の数値を明示していないため、スペック/09 の zoomHeight=200 から逆算し
        // 100px（HiDPI 50pt 相当）を採用する。
        let smallRegionThreshold: CGFloat = 100
        let zoomCoveredAnnotationIDs = Set(project.zoomInsets.map { $0.annotationId })
        for annotation in confirmedAnnotations where !annotation.doNotChange {
            guard let rect = annotation.targetRect ?? annotation.beforeRect ?? annotation.afterRect else { continue }
            if rect.width < smallRegionThreshold || rect.height < smallRegionThreshold {
                if !zoomCoveredAnnotationIDs.contains(annotation.id) {
                    diagnostics.append(Diagnostic(
                        severity: .warning,
                        code: "missing-zoom",
                        message: "\(label(annotation.id)) targets a small region (\(Int(rect.width))×\(Int(rect.height))px) with no ZoomInset — add a zoom inset so the agent can read fine detail.",
                        annotationID: annotation.id
                    ))
                }
            }
        }

        // 18. move-arrow-crossing: move 注釈の移動矢印（source中心→destination中心）同士が交差する（docs/spec/09 §LLM Readability Diagnostics）。
        // destinationAnchor のみの指定は絶対座標を持たないため、幾何を持つ（targetRect + destinationRect 双方あり）move のみ対象。
        let moveArrows: [(id: String, source: PointValue, destination: PointValue)] = confirmedAnnotations
            .filter { $0.type == .move }
            .compactMap { annotation in
                guard let src = annotation.targetRect, let dst = annotation.destinationRect else { return nil }
                let sourceCenter = PointValue(x: src.x + src.width / 2, y: src.y + src.height / 2)
                let destCenter = PointValue(x: dst.x + dst.width / 2, y: dst.y + dst.height / 2)
                return (annotation.id, sourceCenter, destCenter)
            }
            .sorted { $0.id < $1.id }
        for i in 0..<moveArrows.count {
            for j in (i + 1)..<moveArrows.count {
                let a = moveArrows[i], b = moveArrows[j]
                if segmentsIntersect(a.source, a.destination, b.source, b.destination) {
                    diagnostics.append(Diagnostic(
                        severity: .warning,
                        code: "move-arrow-crossing",
                        message: "\(label(a.id)) move arrow crosses \(label(b.id)) — switch to split labels (e.g. '\(label(a.id))→' / '→\(label(a.id))') so the paths don't visually tangle.",
                        annotationID: a.id
                    ))
                }
            }
        }

        // 17. move-destination-offcanvas: move の destinationRect が画像範囲外にはみ出す（docs/spec/09 §LLM Readability Diagnostics）。
        // destinationRect は single モード専用（docs/spec/07）なので比較先は source 画像の寸法のみ。
        // destinationAnchor のみの指定はレイアウト関係の相対指定で絶対座標を持たないため対象外。
        if let sourceImage = project.images.first(where: { $0.role == .source }) {
            let imageWidth = CGFloat(sourceImage.width), imageHeight = CGFloat(sourceImage.height)
            for annotation in confirmedAnnotations where annotation.type == .move {
                guard let dest = annotation.destinationRect else { continue }
                let withinBounds = dest.x >= 0 && dest.y >= 0
                    && dest.x + dest.width <= imageWidth && dest.y + dest.height <= imageHeight
                if !withinBounds {
                    diagnostics.append(Diagnostic(
                        severity: .warning,
                        code: "move-destination-offcanvas",
                        message: "\(label(annotation.id)): move destination falls outside the image bounds — use destinationAnchor or split into separate labels instead.",
                        annotationID: annotation.id
                    ))
                }
            }
        }

        // 16. no-constraint: 確定済み注釈が 1 件以上あるのに doNotChange の制約注釈が 0 件。
        // spec 09 での扱いは「任意で確認」（他行の「警告表示」より弱い）ため severity は .info。
        if !confirmedAnnotations.isEmpty && !confirmedAnnotations.contains(where: { $0.doNotChange }) {
            diagnostics.append(Diagnostic(
                severity: .info,
                code: "no-constraint",
                message: "No do-not-change constraint annotations — consider marking regions that must stay untouched so the agent doesn't modify them by mistake.",
                annotationID: nil
            ))
        }

        // 19. ambiguous-target: 確定済みの 2 件以上が同じ「画面上の文字」を持ち、全件にはコード上の手がかりが無い。
        // 文字だけで要素を探すエージェントは、同じ文言の別の要素（別画面の同じボタン、ヘッダーとフッターの同じリンク）を
        // 選び得る。手がかりを足すよう提案するだけで、同じ文言が並ぶ正当な画面もあるため Export は止めない（info）。
        // 行の集合が完全に一致する場合だけを同一とみなす（部分一致は誤検出が多い）。グループごとに 1 件、表示順で報告する。
        var groupsByText: [[String]: [String]] = [:]
        var textOrder: [[String]] = []
        for annotation in confirmedAnnotations {
            guard let text = VisibleText.normalized(annotation.visibleText) else { continue }
            if groupsByText[text] == nil { textOrder.append(text) }
            groupsByText[text, default: []].append(annotation.id)
        }
        let hasHints = Set(confirmedAnnotations.filter { CodeHints.normalized($0.codeHints) != nil }.map(\.id))
        for text in textOrder {
            guard let ids = groupsByText[text], ids.count > 1,
                  let first = ids.first(where: { !hasHints.contains($0) }) else { continue }
            let quoted = text.count == 1 ? "\"\(text[0])\"" : "\"\(text[0])\" (+\(text.count - 1) lines)"
            diagnostics.append(Diagnostic(
                severity: .info,
                code: "ambiguous-target",
                message: "\(ids.map(label).joined(separator: ", ")) show the same text \(quoted) — add code hints (file, component or selector) so the agent edits the right element.",
                annotationID: first
            ))
        }

        // 2. duplicate-relation: (from, to, kind) が同一の relation。後から現れた方を冗長として報告する。
        var seen: [RelationSignature: String] = [:]
        for relation in project.relations {
            let signature = RelationSignature(from: relation.from, to: relation.to, kind: relation.kind)
            if let firstID = seen[signature] {
                diagnostics.append(Diagnostic(
                    severity: .info,
                    code: "duplicate-relation",
                    message: "\(relation.id) duplicates \(firstID) (same \(label(relation.from))→\(label(relation.to)) \(relation.kind.rawValue)) — redundant for the agent.",
                    annotationID: relation.id
                ))
            } else {
                seen[signature] = relation.id
            }
        }

        // --- variants モード専用の診断（docs/spec/16 Readability Diagnostics 追加） ---
        if project.mode == .variants {
            // variants モードで使用されている variant キー集合。
            let definedVariantKeys = Set(project.images.compactMap { $0.variant?.key })

            // 9. too-many-variants: パネル数 > 4（warning）。
            let variantCount = project.images.filter { $0.variant != nil }.count
            if variantCount > 4 {
                diagnostics.append(Diagnostic(
                    severity: .warning,
                    code: "too-many-variants",
                    message: "\(variantCount) variant panels (threshold: 4) — consider splitting into separate exports so the layout remains readable.",
                    annotationID: nil
                ))
            }

            // 10. empty-variant: どの注釈も rect を持たない variant（info）。
            for asset in project.images {
                guard let variantKey = asset.variant?.key else { continue }
                let hasAnyRect = confirmedAnnotations.contains { annotation in
                    annotation.variantRects?.contains { $0.variantKey == variantKey } == true
                }
                if !hasAnyRect {
                    diagnostics.append(Diagnostic(
                        severity: .info,
                        code: "empty-variant",
                        message: "variant '\(variantKey)' (\(asset.variant?.label ?? variantKey)) has no annotation rects — the panel has nothing to annotate.",
                        annotationID: nil
                    ))
                }
            }

            // 11. dangling-variant-ref: 注釈の variantKey が未定義 variant を指す（error）。
            for annotation in confirmedAnnotations {
                for vr in annotation.variantRects ?? [] {
                    if !definedVariantKeys.contains(vr.variantKey) {
                        diagnostics.append(Diagnostic(
                            severity: .error,
                            code: "dangling-variant-ref",
                            message: "\(label(annotation.id)): variantKey '\(vr.variantKey)' does not match any defined variant — update the annotation or add the variant image.",
                            annotationID: annotation.id
                        ))
                    }
                }
            }

            // 12. variant-instruction-without-rect: variantInstructions の版に対応 rect が無い（error）。
            for annotation in confirmedAnnotations {
                guard let vis = annotation.variantInstructions else { continue }
                let rectKeys = Set(annotation.variantRects?.map { $0.variantKey } ?? [])
                for vi in vis {
                    if !rectKeys.contains(vi.variantKey) {
                        diagnostics.append(Diagnostic(
                            severity: .error,
                            code: "variant-instruction-without-rect",
                            message: "\(label(annotation.id)): variantInstructions has entry for '\(vi.variantKey)' but no matching variantRect — add the rect or remove the instruction override.",
                            annotationID: annotation.id
                        ))
                    }
                }
            }
        }

        // --- Correspondence 診断（docs/spec/17 Readability Diagnostics） ---

        // 定義済み画像の role / variant キー集合を構築する（ImageRef → 画像の解決検証）。
        let definedRoles    = Set(project.images.map { $0.role.rawValue })
        let definedVariants = Set(project.images.compactMap { $0.variant?.key })

        for c in project.correspondences {
            // 13. dangling-imageRef: reference/target の imageRef が未定義画像を指す（error）。
            for (label, ep) in [("reference", c.reference), ("target", c.target)] {
                let ref = ep.imageRef
                let isDefined: Bool
                switch ref.kind {
                case .role:    isDefined = definedRoles.contains(ref.value)
                case .variant: isDefined = definedVariants.contains(ref.value)
                }
                if !isDefined {
                    diagnostics.append(Diagnostic(
                        severity: .error,
                        code: "dangling-imageRef",
                        message: "\(c.id) \(label) imageRef '\(ref.display)' does not match any defined image — update the correspondence or add the image.",
                        annotationID: c.id
                    ))
                }
            }

            // 14. empty-correspondence-instruction: instruction が空（error）。
            if c.instruction.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                diagnostics.append(Diagnostic(
                    severity: .error,
                    code: "empty-correspondence-instruction",
                    message: "\(c.id): correspondence has no instruction text — the agent won't know what to do.",
                    annotationID: c.id
                ))
            }

            // 15. self-correspondence: reference と target が同一 imageRef かつ rect がほぼ一致（warning）。
            // "ほぼ一致" の定義: 各辺の差が 4px 以内（HiDPI 2pt 相当）。
            let selfRefThreshold: CGFloat = 4
            if c.reference.imageRef == c.target.imageRef {
                let rr = c.reference.rect
                let tr = c.target.rect
                let dx = abs(rr.x - tr.x)
                let dy = abs(rr.y - tr.y)
                let dw = abs(rr.width - tr.width)
                let dh = abs(rr.height - tr.height)
                if dx <= selfRefThreshold && dy <= selfRefThreshold
                    && dw <= selfRefThreshold && dh <= selfRefThreshold {
                    diagnostics.append(Diagnostic(
                        severity: .warning,
                        code: "self-correspondence",
                        message: "\(c.id): reference and target point to the same image and nearly identical rect — this self-reference is likely a mistake.",
                        annotationID: c.id
                    ))
                }
            }
        }

        // warning を先に、その中で ID 昇順に安定ソートする。
        return diagnostics.sorted { lhs, rhs in
            if lhs.severity != rhs.severity {
                return severityRank(lhs.severity) < severityRank(rhs.severity)
            }
            let lid = lhs.annotationID ?? "", rid = rhs.annotationID ?? ""
            if lid != rid { return lid < rid }
            // 同一 ID で複数検査がヒットした場合は code で決定的に並べる（ソート安定性）。
            return lhs.code < rhs.code
        }
    }

    /// 線分 p1-p2 と p3-p4 が真に交差するかを判定する（端点共有・共線接触は false）。
    /// move-arrow-crossing のためだけの純粋な幾何ヘルパー。
    private func segmentsIntersect(_ p1: PointValue, _ p2: PointValue, _ p3: PointValue, _ p4: PointValue) -> Bool {
        func cross(_ o: PointValue, _ a: PointValue, _ b: PointValue) -> CGFloat {
            (a.x - o.x) * (b.y - o.y) - (a.y - o.y) * (b.x - o.x)
        }
        let d1 = cross(p3, p4, p1), d2 = cross(p3, p4, p2)
        let d3 = cross(p1, p2, p3), d4 = cross(p1, p2, p4)
        return ((d1 > 0 && d2 < 0) || (d1 < 0 && d2 > 0))
            && ((d3 > 0 && d4 < 0) || (d3 < 0 && d4 > 0))
    }

    private func severityRank(_ severity: Severity) -> Int {
        switch severity {
        case .error:   return 0
        case .warning: return 1
        case .info:    return 2
        }
    }

    /// constraint-conflict 判定に使う、注釈の ID と座標空間ごとの rect。
    private struct RegionSpaces {
        let id: String
        let targetRect: RectValue?
        let beforeRect: RectValue?
        let afterRect: RectValue?
        let variantRects: [VariantRect]

        init(_ annotation: Annotation) {
            id = annotation.id
            targetRect = annotation.targetRect
            beforeRect = annotation.beforeRect
            afterRect = annotation.afterRect
            variantRects = annotation.variantRects ?? []
        }

        var hasAnyRect: Bool {
            targetRect != nil || beforeRect != nil || afterRect != nil || !variantRects.isEmpty
        }

        /// その variantKey の空間の rect。同じキーが複数あれば最後の rect（後勝ち）。
        func variantRect(for key: String) -> RectValue? {
            variantRects.last { $0.variantKey == key }?.rect
        }

        /// 同じ座標空間の rect 同士が 1 組でも重なるか。別の空間（別画像）の rect は比べない。
        func overlapsInSharedSpace(with change: RegionSpaces) -> Bool {
            if let rect = targetRect, let other = change.targetRect, rect.overlaps(other) { return true }
            if let rect = beforeRect, let other = change.beforeRect, rect.overlaps(other) { return true }
            if let rect = afterRect, let other = change.afterRect, rect.overlaps(other) { return true }
            guard !change.variantRects.isEmpty else { return false }
            for variant in variantRects {
                guard let rect = variantRect(for: variant.variantKey),
                      let other = change.variantRect(for: variant.variantKey) else { continue }
                if rect.overlaps(other) { return true }
            }
            return false
        }
    }

    /// duplicate-relation 判定のための (from, to, kind) キー。
    private struct RelationSignature: Hashable {
        let from: String
        let to: String
        let kind: RelationKind
    }
}
