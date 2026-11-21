import CoreGraphics
import Foundation

/// 変更（注釈）のコピー＆ペースト（docs/spec/07「変更のコピーと貼り付け」）。
///
/// 同じ画面の別の撮影（解像度違い・次のラウンド・別のプロジェクト）へ、指示と保護範囲を描き直さずに
/// 持ち込むための形式。コピーした注釈を画像寸法と一緒に保存し、貼り付け先の画像寸法に合わせて座標を写す。
///
/// - 貼り付け先では ID を新しく採番する（`A1..An` は貼り付け先の並びで決まる）。
/// - 一緒にコピーした注釈どうしの Relation と、移動先アンカーの参照は新しい ID へ付け替える。
///   コピーに含まれない注釈への参照は落とす（別の要素への誤った主張になるため）。
/// - Zoom・Verdict・Correspondence・Directive など、注釈の外にある従属データはコピーしない。
/// - 縦横比が違う画像へ写した、画像からはみ出して位置を詰めた、などで位置が近似になった変更は
///   「要確認（Needs work）」にして、Export の readiness gate で位置の確認を求める。
enum AnnotationClipboard {
    /// ペーストボードの独自型（内容は JSON）。他のアプリには、読める説明文（plain text）も一緒に書く。
    static let pasteboardType = "com.patchlens.changes"
    static let formatVersion = 1
    /// 1 回で扱う変更の上限。ペーストボードは他のアプリも書けるため、受け取る量を制限する。
    static let maxAnnotations = 500
    static let maxRelations = 2000
    static let maxPayloadBytes = 8 * 1024 * 1024
    /// 縦横の倍率の差がこれ以下なら、同じ画面の解像度違い（等倍率）とみなす。
    static let uniformScaleTolerance: CGFloat = 0.01

    // MARK: - Clip

    /// コピー元の 1 パネル（画像）。`key` は `target` / `before` / `after` / `variant:<key>`。
    struct Panel: Codable, Equatable {
        var key: String
        var label: String?
        var width: Int
        var height: Int
    }

    struct Clip: Codable, Equatable {
        var formatVersion: Int
        var sourceProjectID: UUID
        var sourceMode: ProjectMode
        var panels: [Panel]
        var annotations: [Annotation]
        var relations: [Relation]
    }

    enum PasteError: Error, Equatable, LocalizedError {
        case unreadable
        case unsupportedVersion(Int)
        case tooLarge
        case incompatibleModes(from: ProjectMode, to: ProjectMode)
        case annotationLimitReached
        case nothingToPaste(skipped: Int)

        var errorDescription: String? {
            switch self {
            case .unreadable:
                return "The clipboard does not contain PatchLens changes that can be read."
            case .unsupportedVersion(let version):
                return "These changes were copied by a newer PatchLens (format \(version)). Update PatchLens to paste them."
            case .tooLarge:
                return "Too many changes to paste at once (up to \(AnnotationClipboard.maxAnnotations))."
            case .incompatibleModes(let from, let to):
                return "Changes copied from a \(AnnotationClipboard.modeName(from)) project cannot be pasted into a \(AnnotationClipboard.modeName(to)) project. Variants changes can only be pasted into a variants project."
            case .annotationLimitReached:
                return "This project has reached the annotation ID limit."
            case .nothingToPaste(let skipped):
                return skipped == 0
                    ? "There are no changes to paste."
                    : "None of the copied changes can be placed in this project (\(skipped) skipped: arrows, text and freehand marks need a single-image project, and variants are matched by panel name)."
            }
        }
    }

    struct PasteSummary: Equatable {
        /// 貼り付けた注釈の新しい ID（貼り付け順）。
        var pastedIDs: [String] = []
        var relationCount = 0
        /// 位置が近似になり「要確認」にした数。
        var approximatedCount = 0
        /// 貼り付け先で表せず、貼らなかった数（形状・版の不一致）。
        var skippedCount = 0
        /// 落とした参照（コピーに含まれない注釈への Relation・移動先アンカー、対応する版が無い版別矩形・指示）。
        var droppedReferenceCount = 0

        /// 貼り付け後に見せる 1 文。
        var message: String {
            var parts = ["Pasted \(pastedIDs.count) change\(pastedIDs.count == 1 ? "" : "s")"]
            if relationCount > 0 { parts.append("\(relationCount) relation\(relationCount == 1 ? "" : "s")") }
            var text = parts.joined(separator: " with ") + "."
            if approximatedCount > 0 {
                text += " \(approximatedCount) \(approximatedCount == 1 ? "was" : "were") placed approximately and marked Needs work — check the position."
            }
            if skippedCount > 0 {
                text += " \(skippedCount) could not be placed here and \(skippedCount == 1 ? "was" : "were") skipped."
            }
            if droppedReferenceCount > 0 {
                text += " \(droppedReferenceCount) link\(droppedReferenceCount == 1 ? "" : "s") to items that were not copied \(droppedReferenceCount == 1 ? "was" : "were") left out."
            }
            return text
        }
    }

    static func modeName(_ mode: ProjectMode) -> String {
        switch mode {
        case .single: return "single-image"
        case .beforeAfter: return "before/after"
        case .variants: return "variants"
        }
    }

    // MARK: - Copy

    /// `ids` の注釈（プロジェクト内の並び順）をコピーする。該当が無ければ nil。
    static func clip(of ids: some Collection<Annotation.ID>, in project: ProjectDocument) -> Clip? {
        let selected = Set(ids)
        let annotations = project.annotations.filter { selected.contains($0.id) }
        guard !annotations.isEmpty else { return nil }
        let copiedIDs = Set(annotations.map(\.id))
        let relations = project.relations.filter { copiedIDs.contains($0.from) && copiedIDs.contains($0.to) }
        return Clip(formatVersion: formatVersion, sourceProjectID: project.id, sourceMode: project.mode,
                    panels: panels(of: project), annotations: annotations, relations: relations)
    }

    static func encode(_ clip: Clip) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return try encoder.encode(clip)
    }

    /// ペーストボードの値を読む。他のアプリが同じ型で書いた不正な値も、ここで拒否する。
    static func decode(_ data: Data) throws -> Clip {
        guard data.count <= maxPayloadBytes else { throw PasteError.tooLarge }
        // 版だけ先に読み、新しい版の値を現在の型へ無理に当てはめない。
        struct Version: Decodable { var formatVersion: Int }
        guard let version = try? JSONDecoder().decode(Version.self, from: data) else { throw PasteError.unreadable }
        guard version.formatVersion == formatVersion else { throw PasteError.unsupportedVersion(version.formatVersion) }
        guard let clip = try? JSONDecoder().decode(Clip.self, from: data) else { throw PasteError.unreadable }
        guard clip.annotations.count <= maxAnnotations, clip.relations.count <= maxRelations else { throw PasteError.tooLarge }
        guard Set(clip.annotations.map(\.id)).count == clip.annotations.count,
              Set(clip.panels.map(\.key)).count == clip.panels.count,
              clip.annotations.allSatisfy(AnnotationBatchEditor.isPersistable) else {
            throw PasteError.unreadable
        }
        return clip
    }

    /// 他のアプリ（チャット・Issue）へ貼ったときに読める説明。表示ラベルはコピー元の並びで付ける。
    static func plainText(of clip: Clip, labels: [String: String]) -> String {
        clip.annotations.map { annotation in
            let label = labels[annotation.id] ?? annotation.id
            let kind = annotation.doNotChange ? "Do not change" : annotation.type.rawValue.capitalized
            let instruction = annotation.instruction
                .components(separatedBy: .newlines)
                .map { $0.trimmingCharacters(in: .whitespaces) }
                .filter { !$0.isEmpty }
                .joined(separator: " ")
            var line = "\(label) (\(kind)): \(instruction.isEmpty ? "(no instruction)" : instruction)"
            if let visible = annotation.visibleText {
                line += " — visible text: " + visible.map { "\"\($0)\"" }.joined(separator: ", ")
            }
            if let hints = annotation.codeHints {
                line += " — code hints: " + hints.map { "\($0.kind.prefix) \($0.value)" }.joined(separator: ", ")
            }
            return line
        }.joined(separator: "\n")
    }

    // MARK: - Paste

    /// `clip` を `project` の末尾へ貼り付ける。採番・Relation 追加まで `project` を直接更新する。
    /// 1 件も貼れない場合は throw し、`project` を変更しない。
    static func paste(_ clip: Clip, into project: inout ProjectDocument) throws -> PasteSummary {
        let mapping = try PanelMapping(clip: clip, destination: project)
        var summary = PasteSummary()
        var working = project
        var newIDs: [String: String] = [:]
        var pasted: [Annotation] = []

        for source in clip.annotations {
            guard var placed = mapping.place(source, summary: &summary) else {
                summary.skippedCount += 1
                continue
            }
            guard working.annotationSeq >= 0, working.annotationSeq < Int.max else {
                throw PasteError.annotationLimitReached
            }
            working.annotationSeq += 1
            placed.id = "A\(working.annotationSeq)"
            newIDs[source.id] = placed.id
            pasted.append(placed)
        }
        guard !pasted.isEmpty else { throw PasteError.nothingToPaste(skipped: summary.skippedCount) }

        // 同じ注釈を同じプロジェクトへ貼った場合は、元の真上に重ならないよう Duplicate と同じ規則でずらす。
        let samePlacement = clip.sourceProjectID == project.id && clip.sourceMode == project.mode && mapping.isIdentity
        for index in pasted.indices {
            var annotation = pasted[index]
            if let anchor = annotation.destinationAnchor {
                if let remapped = newIDs[anchor.relativeTo] {
                    annotation.destinationAnchor?.relativeTo = remapped
                } else {
                    annotation.destinationAnchor = nil
                    summary.droppedReferenceCount += 1
                }
            }
            if samePlacement {
                let document = working
                var moved = AnnotationBatchEditor.duplicate(annotation, newID: annotation.id) { role in
                    pixelSize(of: role, in: document)
                }
                // Duplicate は常に要確認にするが、貼り付けは元の状態を保つ（位置は同じ画像上で数 px ずれるだけ）。
                moved.status = annotation.status
                moved.exclusionReason = annotation.exclusionReason
                annotation = moved
            }
            pasted[index] = annotation
        }
        working.annotations.append(contentsOf: pasted)

        var relationIDs = working.relations.map(\.id)
        for relation in clip.relations {
            guard let from = newIDs[relation.from], let to = newIDs[relation.to] else {
                summary.droppedReferenceCount += 1
                continue
            }
            var copy = relation
            copy.id = nextReusableID(prefix: "R", ids: relationIDs)
            copy.from = from
            copy.to = to
            relationIDs.append(copy.id)
            working.relations.append(copy)
            summary.relationCount += 1
        }

        summary.pastedIDs = pasted.map(\.id)
        project = working
        return summary
    }

    /// 画像の実ピクセル寸法（不明・不正なら nil）。
    static func pixelSize(of role: AnnotationRectRole, in project: ProjectDocument) -> CGSize? {
        let asset: ImageAsset?
        switch role {
        case .target: asset = project.images.first { $0.role == .source && $0.variant == nil }
        case .before: asset = project.images.first { $0.role == .before }
        case .after: asset = project.images.first { $0.role == .after }
        case .variant(let key): asset = project.images.first { $0.variant?.key == key }
        }
        guard let asset, asset.hasValidPixelDimensions else { return nil }
        return CGSize(width: CGFloat(asset.width), height: CGFloat(asset.height))
    }

    // MARK: - Internals

    static func panels(of project: ProjectDocument) -> [Panel] {
        var panels: [Panel] = []
        for image in project.images where image.hasValidPixelDimensions {
            let key: String
            if let variant = image.variant {
                key = "variant:" + variant.key
            } else {
                switch image.role {
                case .source: key = "target"
                case .before: key = "before"
                case .after: key = "after"
                }
            }
            guard !panels.contains(where: { $0.key == key }) else { continue }
            panels.append(Panel(key: key, label: image.variant?.label, width: image.width, height: image.height))
        }
        return panels
    }

    static func nextReusableID(prefix: Character, ids: [String]) -> String {
        let numbers = Set(ids.compactMap { id -> Int? in
            guard id.first == prefix, let number = Int(id.dropFirst()), number > 0 else { return nil }
            return number
        })
        let maximum = numbers.max() ?? 0
        if maximum < Int.max { return "\(prefix)\(maximum + 1)" }
        var candidate = 1
        while numbers.contains(candidate) { candidate += 1 }
        return "\(prefix)\(candidate)"
    }

    /// コピー元のパネル座標を、貼り付け先のパネル座標へ写す。
    struct Transform: Equatable {
        var scaleX: CGFloat
        var scaleY: CGFloat
        /// 貼り付け先の画像寸法（不明なら nil。はみ出しを詰めない）。
        var bounds: CGSize?

        static let identity = Transform(scaleX: 1, scaleY: 1, bounds: nil)

        init(scaleX: CGFloat, scaleY: CGFloat, bounds: CGSize?) {
            self.scaleX = scaleX
            self.scaleY = scaleY
            self.bounds = bounds
        }

        init(from source: CGSize?, to destination: CGSize?) {
            guard let source, let destination, source.width > 0, source.height > 0 else {
                self.init(scaleX: 1, scaleY: 1, bounds: destination)
                return
            }
            self.init(scaleX: destination.width / source.width, scaleY: destination.height / source.height, bounds: destination)
        }

        var isUniform: Bool {
            abs(scaleX - scaleY) <= AnnotationClipboard.uniformScaleTolerance * max(scaleX, scaleY)
        }

        var isIdentity: Bool { scaleX == 1 && scaleY == 1 }

        func point(_ p: PointValue) -> PointValue {
            PointValue(x: p.x * scaleX, y: p.y * scaleY)
        }

        /// 拡縮し、画像の外へ出た分を内側へ詰める。詰めた場合は `clamped` を true にする。
        func rect(_ r: RectValue, clamped: inout Bool) -> RectValue {
            // 同じ寸法の画像どうしでは座標をそのまま保つ（元から画像外へはみ出す指定も変えない）。
            guard !isIdentity else { return r }
            var result = RectValue(x: r.x * scaleX, y: r.y * scaleY, width: r.width * scaleX, height: r.height * scaleY)
            guard let bounds, bounds.width > 0, bounds.height > 0 else { return result }
            func fit(origin: inout CGFloat, length: inout CGFloat, limit: CGFloat) {
                if length > limit { length = limit }
                let fitted = min(max(origin, 0), limit - length)
                if fitted != origin { origin = fitted }
            }
            let before = result
            fit(origin: &result.x, length: &result.width, limit: bounds.width)
            fit(origin: &result.y, length: &result.height, limit: bounds.height)
            // 写した結果が画像の外へ出たため詰めた。位置は近似になる。
            if result != before { clamped = true }
            return result
        }

        func callout(_ c: Callout) -> Callout {
            Callout(labelPosition: point(c.labelPosition), arrowStart: point(c.arrowStart), arrowEnd: point(c.arrowEnd))
        }
    }

    /// コピー元と貼り付け先のモードから、矩形の写し方を決める。
    struct PanelMapping {
        var sourceMode: ProjectMode
        var destinationMode: ProjectMode
        var target: Transform = .identity
        var before: Transform = .identity
        var after: Transform = .identity
        /// variants: コピー元の版キー → 貼り付け先の版キーと変換。
        var variants: [String: (key: String, transform: Transform)] = [:]

        init(clip: Clip, destination: ProjectDocument) throws {
            sourceMode = clip.sourceMode
            destinationMode = destination.mode
            let sourceSizes = Dictionary(uniqueKeysWithValues: clip.panels.map {
                ($0.key, CGSize(width: CGFloat($0.width), height: CGFloat($0.height)))
            })
            func size(_ key: String) -> CGSize? { sourceSizes[key].flatMap { $0.width > 0 && $0.height > 0 ? $0 : nil } }
            let destTarget = AnnotationClipboard.pixelSize(of: .target, in: destination)
            let destBefore = AnnotationClipboard.pixelSize(of: .before, in: destination)
            let destAfter = AnnotationClipboard.pixelSize(of: .after, in: destination)

            switch (sourceMode, destinationMode) {
            case (.single, .single):
                target = Transform(from: size("target"), to: destTarget)
            case (.single, .beforeAfter):
                // single の画像は「いまの画面」。before（現状）へ写す。
                before = Transform(from: size("target"), to: destBefore)
            case (.beforeAfter, .single):
                before = Transform(from: size("before"), to: destTarget)
                after = Transform(from: size("after"), to: destTarget)
            case (.beforeAfter, .beforeAfter):
                before = Transform(from: size("before"), to: destBefore)
                after = Transform(from: size("after"), to: destAfter)
            case (.variants, .variants):
                // 版はキーで、無ければ表示名（大文字小文字を区別しない）で対応付ける。
                let destinationVariants = destination.images.compactMap { image in image.variant.map { (image, $0) } }
                for panel in clip.panels where panel.key.hasPrefix("variant:") {
                    let sourceKey = String(panel.key.dropFirst("variant:".count))
                    let match = destinationVariants.first { $0.1.key == sourceKey }
                        ?? destinationVariants.first { variant in
                            guard let label = panel.label?.trimmingCharacters(in: .whitespaces), !label.isEmpty else { return false }
                            return variant.1.label.trimmingCharacters(in: .whitespaces).caseInsensitiveCompare(label) == .orderedSame
                        }
                    guard let match else { continue }
                    let (image, variant) = match
                    let destSize = image.hasValidPixelDimensions ? CGSize(width: CGFloat(image.width), height: CGFloat(image.height)) : nil
                    variants[sourceKey] = (variant.key, Transform(from: size(panel.key), to: destSize))
                }
            default:
                throw PasteError.incompatibleModes(from: sourceMode, to: destinationMode)
            }
        }

        /// 位置を写さずに済む（同じモード・同じ寸法）か。
        var isIdentity: Bool {
            [target, before, after].allSatisfy(\.isIdentity)
                && variants.allSatisfy { $0.key == $0.value.key && $0.value.transform.isIdentity }
        }

        /// 1 件を貼り付け先の座標へ写す。表せない場合は nil。
        func place(_ source: Annotation, summary: inout PasteSummary) -> Annotation? {
            var result = source
            result.mode = destinationMode
            var approximate = false
            var clamped = false

            func mapped(_ rect: RectValue?, _ transform: Transform) -> RectValue? {
                guard let rect else { return nil }
                if !transform.isUniform { approximate = true }
                return transform.rect(rect, clamped: &clamped)
            }

            switch (sourceMode, destinationMode) {
            case (.single, .single):
                result.targetRect = mapped(source.targetRect, target)
                result.destinationRect = mapped(source.destinationRect, target)
                result.pathPoints = source.pathPoints?.map(target.point)
                result.callout = source.callout.map(target.callout)
                if let delta = source.moveDelta {
                    result.moveDelta = MoveDelta(dx: delta.dx * target.scaleX, dy: delta.dy * target.scaleY)
                }
            case (.single, .beforeAfter):
                // 矢印・テキスト・自由曲線は single 専用の描き方（キャンバスでも作れない）。
                guard source.shape == .rect, source.targetRect != nil else { return nil }
                result.targetRect = nil
                result.beforeRect = mapped(source.targetRect, before)
                result.afterRect = nil
                result.callout = nil
                result.destinationRect = nil
                result.moveDelta = nil
                result.pathPoints = nil
            case (.beforeAfter, .single):
                // before（現状）を優先し、無ければ after の位置を使う。
                if let rect = source.beforeRect {
                    result.targetRect = mapped(rect, before)
                } else if let rect = source.afterRect {
                    result.targetRect = mapped(rect, after)
                } else {
                    return nil
                }
                result.beforeRect = nil
                result.afterRect = nil
                result.callout = nil
                result.destinationRect = nil
                result.moveDelta = nil
            case (.beforeAfter, .beforeAfter):
                result.beforeRect = mapped(source.beforeRect, before)
                result.afterRect = mapped(source.afterRect, after)
                guard result.beforeRect != nil || result.afterRect != nil else { return nil }
                if let delta = source.moveDelta {
                    let transform = source.beforeRect != nil ? before : after
                    result.moveDelta = MoveDelta(dx: delta.dx * transform.scaleX, dy: delta.dy * transform.scaleY)
                }
            case (.variants, .variants):
                var rects: [VariantRect] = []
                for variantRect in source.variantRects ?? [] {
                    guard let match = variants[variantRect.variantKey],
                          !rects.contains(where: { $0.variantKey == match.key }) else {
                        summary.droppedReferenceCount += 1
                        continue
                    }
                    var copy = variantRect
                    copy.variantKey = match.key
                    copy.rect = mapped(variantRect.rect, match.transform) ?? variantRect.rect
                    copy.callout = variantRect.callout.map(match.transform.callout)
                    rects.append(copy)
                }
                guard !rects.isEmpty else { return nil }
                result.variantRects = rects
                let mappedKeys = Set(rects.map(\.variantKey))
                let instructions = (source.variantInstructions ?? []).compactMap { item -> VariantInstruction? in
                    guard let match = variants[item.variantKey], mappedKeys.contains(match.key) else {
                        summary.droppedReferenceCount += 1
                        return nil
                    }
                    return VariantInstruction(variantKey: match.key, instruction: item.instruction)
                }
                result.variantInstructions = instructions.isEmpty ? nil : instructions
                if let delta = source.moveDelta, let first = source.variantRects?.first, let match = variants[first.variantKey] {
                    result.moveDelta = MoveDelta(dx: delta.dx * match.transform.scaleX, dy: delta.dy * match.transform.scaleY)
                }
            default:
                return nil
            }

            guard AnnotationBatchEditor.isPersistable(result) else { return nil }
            if approximate || clamped {
                summary.approximatedCount += 1
                result.status = .candidate
                result.exclusionReason = nil
            }
            return result
        }
    }
}
