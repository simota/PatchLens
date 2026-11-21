import Foundation

enum ProjectMode: String, Codable {
    case single
    case beforeAfter
    /// 同一画面を複数プラットフォーム（Web / App 等）で並置するモード（docs/spec/16）。
    /// 状態軸 before/after は使わず、各 variant を単一状態（目標）として並べる。
    case variants
}

/// プロジェクトのルートモデル。`.patchlens` パッケージの `project.json` に対応する（docs/spec/10）。
struct ProjectDocument: Codable, Identifiable, Equatable {
    var id: UUID
    var schemaVersion: String
    var title: String
    var goal: String
    var screenName: String
    var preparedBy: String
    /// この画面全体のコード上の手がかり（経路・画面のファイルなど）。変更ごとの `Annotation.codeHints` とは
    /// 別に、どの変更にも共通する所在を 1 か所で渡す。空なら nil（キーごと省略、docs/spec/07）。
    var codeHints: [CodeHint]?
    var mode: ProjectMode
    var images: [ImageAsset]
    /// 編集した注釈の判定だけを失効させる。初期化・デコードや文書全体の置換では observer が
    /// 呼ばれないため、Open / Undo / Redo はその時点の注釈と判定を一緒に復元できる。
    var annotations: [Annotation] {
        didSet {
            guard !verdicts.isEmpty, oldValue != annotations else { return }
            // 判定は採点時の注釈に対するもの。直接の配列編集・入れ子の矩形編集も同じ境界で
            // 失効させる。ID ごとに比べ、並べ替えや別注釈の変更で有効な判定まで失わない。
            // 重複 ID は decode 時に拒否するが、編集途中の値でも辞書生成を trap させない。
            let previousByID = Dictionary(grouping: oldValue, by: \.id)
            let currentByID = Dictionary(grouping: annotations, by: \.id)
            verdicts.removeAll { previousByID[$0.annotationID] != currentByID[$0.annotationID] }
        }
    }
    /// 注釈 ID（`A1`, `A2` …）採番の単調増加カウンタ（高水位マーク）。削除済み番号を再利用しないため、
    /// 外部ドキュメント（Issue / PR）が `A3` を参照しても、同じ番号が別注釈に振り直されない（ID 安定性）。
    /// decode 時に `max(永続値, 既存注釈の最大番号)` へ自己修復するので旧プロジェクトも安全（docs/spec/07）。
    var annotationSeq: Int
    var diffGroups: [DiffGroup]
    var zoomInsets: [ZoomInset]
    var relations: [Relation]
    /// 画像をまたぐ「基準→対象」の対応・差異指示（docs/spec/17）。Relation の画像跨ぎ版で別レイヤー。
    var correspondences: [Correspondence]
    /// プロジェクト全体に効くデザイン方向性指示（docs/spec/14）。ローカル注釈とは別レイヤー。
    var directives: [ProjectDirective]
    /// 出力画像に適用する個人情報マスク領域（docs/spec/07）。注釈とは独立したレイヤー。
    /// instructions.md / annotations.json には出力されない。エクスポート時のみ適用。
    var redactions: [Redaction]
    /// Conformance Pass の検証画像（post-fix スクショ）。未実施プロジェクトでは nil。
    var verifyImageRef: ImageAsset?
    /// Conformance Pass の領域単位判定。未実施では空。
    var verdicts: [ConformanceVerdict]
    /// Conformance-Driven Re-Request（収束ループ）の現在ラウンド番号（1 始まり）。
    /// 初回依頼は 1。`startFollowUpRound()` のたびに +1 される。
    var round: Int
    /// 過去ラウンドのスナップショット履歴（収束までのラウンド数計測用）。未実施では空。
    var roundHistory: [ConformanceRound]
    var exportConfig: ExportConfig

    // MARK: - Codable

    enum CodingKeys: String, CodingKey {
        case id, schemaVersion, title, goal, screenName, preparedBy, codeHints
        case mode, images, annotations, diffGroups, zoomInsets, relations, correspondences
        case directives, redactions, verifyImageRef, verdicts, round, roundHistory, exportConfig
        case annotationSeq
    }

    /// カスタム decode: `screenName` / `preparedBy` は旧プロジェクトファイルに存在しない可能性があるため
    /// `decodeIfPresent` でキー不在時にデフォルト値 `""` を返す（後方互換性）。
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id             = try c.decode(UUID.self, forKey: .id)
        schemaVersion  = try c.decode(String.self, forKey: .schemaVersion)
        // 新しい版のキーや enum 値は解釈できず、保存時に現行版へ正規化すると黙って失われる。
        // 他フィールドの decode 失敗より先に判定し、理由の分かるエラーにする。
        guard Self.canRead(schemaVersion: schemaVersion) else {
            throw PatchLensError.unsupportedSchemaVersion(schemaVersion)
        }
        title          = try c.decode(String.self, forKey: .title)
        goal           = try c.decodeIfPresent(String.self, forKey: .goal) ?? ""
        screenName     = try c.decodeIfPresent(String.self, forKey: .screenName) ?? ""
        preparedBy     = try c.decodeIfPresent(String.self, forKey: .preparedBy) ?? ""
        codeHints      = CodeHints.normalized(try c.decodeIfPresent([CodeHint].self, forKey: .codeHints))
        mode           = try c.decode(ProjectMode.self, forKey: .mode)
        images         = try c.decodeIfPresent([ImageAsset].self, forKey: .images) ?? []
        annotations    = try c.decodeIfPresent([Annotation].self, forKey: .annotations) ?? []
        diffGroups     = try c.decodeIfPresent([DiffGroup].self, forKey: .diffGroups) ?? []
        zoomInsets     = try c.decodeIfPresent([ZoomInset].self, forKey: .zoomInsets) ?? []
        relations      = try c.decodeIfPresent([Relation].self, forKey: .relations) ?? []
        correspondences = try c.decodeIfPresent([Correspondence].self, forKey: .correspondences) ?? []
        directives     = try c.decodeIfPresent([ProjectDirective].self, forKey: .directives) ?? []
        redactions     = try c.decodeIfPresent([Redaction].self, forKey: .redactions) ?? []
        verifyImageRef = try c.decodeIfPresent(ImageAsset.self, forKey: .verifyImageRef)
        verdicts       = try c.decodeIfPresent([ConformanceVerdict].self, forKey: .verdicts) ?? []
        // round は旧プロジェクトファイルに存在しないため不在時は 1（初回依頼）にフォールバック。
        round          = try c.decodeIfPresent(Int.self, forKey: .round) ?? 1
        roundHistory   = try c.decodeIfPresent([ConformanceRound].self, forKey: .roundHistory) ?? []
        exportConfig   = try c.decode(ExportConfig.self, forKey: .exportConfig)
        // annotationSeq は注釈 ID 採番の高水位マーク。旧プロジェクトファイルには存在しないため、
        // 不在時は既存注釈の最大番号から導出する。永続値があってもそれと既存最大の大きい方を採り、
        // 「カウンタ < 既存最大」という不整合（番号再利用の余地）を load 時点で排除する（ID 安定性の保証）。
        let decodedSeq = try c.decodeIfPresent(Int.self, forKey: .annotationSeq) ?? 0
        // 削除済み注釈の内部 ID も roundHistory / verdicts に残る。それらを再採番すると、
        // 過去ラウンドの参照が無関係な新しい注釈を指してしまう。
        var referencedIDs: [String] = annotations.map(\.id)
        referencedIDs += verdicts.map(\.annotationID)
        for history in roundHistory {
            referencedIDs += history.residualIDs
            referencedIDs += history.verdicts.map(\.annotationID)
        }
        let maxExisting = referencedIDs.compactMap { id -> Int? in
            guard id.first == "A" else { return nil }
            return Int(id.dropFirst())
        }.max() ?? 0
        annotationSeq = max(decodedSeq, maxExisting)

        // デコード成功後は注釈 ID が辞書キーになり、カウンターは非負の値として扱う。
        // 重複 ID は辞書生成を trap させるため、曖昧な参照を読み込み時に拒否する。
        guard Set(annotations.map(\.id)).count == annotations.count else {
            throw DecodingError.dataCorruptedError(forKey: .annotations, in: c,
                                                   debugDescription: "Annotation IDs must be unique.")
        }
        guard decodedSeq >= 0 else {
            throw DecodingError.dataCorruptedError(forKey: .annotationSeq, in: c,
                                                   debugDescription: "Annotation sequence must be nonnegative.")
        }
        guard round > 0 else {
            throw DecodingError.dataCorruptedError(forKey: .round, in: c,
                                                   debugDescription: "Round must be positive.")
        }
        guard diffGroups.allSatisfy({ $0.diffPixels >= 0 && (0...1).contains($0.confidence) }) else {
            throw DecodingError.dataCorruptedError(forKey: .diffGroups, in: c,
                                                   debugDescription: "Diff pixel counts and confidence must be valid.")
        }
        guard verdicts.allSatisfy({ (0...1).contains($0.changedPixelRatio) }),
              roundHistory.allSatisfy({ history in
                  history.round > 0 && history.resolvedCount >= 0
                      && history.verdicts.allSatisfy { (0...1).contains($0.changedPixelRatio) }
              }) else {
            throw DecodingError.dataCorruptedError(forKey: .verdicts, in: c,
                                                   debugDescription: "Verdict ratios and round history counts must be valid.")
        }
        guard redactions.allSatisfy({ $0.radius > 0 && Int(exactly: $0.radius.rounded()) != nil }) else {
            throw DecodingError.dataCorruptedError(forKey: .redactions, in: c,
                                                   debugDescription: "Redaction radii must be positive, representable pixel values.")
        }
        // マスクの適用先が読めない値だと、どの画像にも焼き込まれず個人情報がそのまま出力される。
        // 手で編集された project.json などは、黙って無視せず開く時点で拒否する（docs/spec/07）。
        let maskRoles = Set([ImageAsset.Role.source, .before, .after].map(\.rawValue))
        guard redactions.allSatisfy({ redaction in
            guard let ref = redaction.imageRef else { return true }
            switch ref.kind {
            case .role:    return maskRoles.contains(ref.value)
            case .variant: return !ref.value.isEmpty
            }
        }) else {
            throw DecodingError.dataCorruptedError(forKey: .redactions, in: c,
                                                   debugDescription: "Redaction image targets must name an image role (source, before, after) or a variant key.")
        }
        guard zoomInsets.allSatisfy({ $0.magnification > 0 && Int(exactly: $0.magnification.rounded()) != nil }) else {
            throw DecodingError.dataCorruptedError(forKey: .zoomInsets, in: c,
                                                   debugDescription: "Zoom magnification must be positive and representable.")
        }
    }

    // MARK: - Memberwise init (テスト・ViewModel から利用)

    init(
        id: UUID,
        schemaVersion: String,
        title: String,
        goal: String,
        screenName: String = "",
        preparedBy: String = "",
        codeHints: [CodeHint]? = nil,
        mode: ProjectMode,
        images: [ImageAsset],
        annotations: [Annotation],
        annotationSeq: Int = 0,
        diffGroups: [DiffGroup],
        zoomInsets: [ZoomInset],
        relations: [Relation] = [],
        correspondences: [Correspondence] = [],
        directives: [ProjectDirective] = [],
        redactions: [Redaction] = [],
        verifyImageRef: ImageAsset? = nil,
        verdicts: [ConformanceVerdict] = [],
        round: Int = 1,
        roundHistory: [ConformanceRound] = [],
        exportConfig: ExportConfig
    ) {
        self.id            = id
        self.schemaVersion = schemaVersion
        self.title         = title
        self.goal          = goal
        self.screenName    = screenName
        self.preparedBy    = preparedBy
        self.codeHints     = CodeHints.normalized(codeHints)
        self.mode          = mode
        self.images        = images
        self.annotations   = annotations
        self.annotationSeq = annotationSeq
        self.diffGroups    = diffGroups
        self.zoomInsets    = zoomInsets
        self.relations     = relations
        self.correspondences = correspondences
        self.directives    = directives
        self.redactions    = redactions
        self.verifyImageRef = verifyImageRef
        self.verdicts      = verdicts
        self.round         = round
        self.roundHistory  = roundHistory
        self.exportConfig  = exportConfig
    }

    /// このアプリが書き出すドキュメントのスキーマ版。保存時に必ずこの値へ正規化される
    /// （旧版ファイルを再保存すると新世代キーを含むため、旧 schemaVersion のままでは嘘になる）。
    static let currentSchemaVersion = "1.5.0"

    /// 読み込める schemaVersion か。`MAJOR.MINOR.PATCH` 形式で、現行版以下のものだけを受け付ける。
    /// minor 版でもキーが追加されてきたため、現行より新しい版は minor / patch 差でも拒否する。
    static func canRead(schemaVersion: String) -> Bool {
        guard let version = numericVersion(schemaVersion),
              let current = numericVersion(currentSchemaVersion) else { return false }
        return !current.lexicographicallyPrecedes(version)
    }

    private static func numericVersion(_ string: String) -> [Int]? {
        let parts = string.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 3 else { return nil }
        let numbers = parts.compactMap { part -> Int? in
            guard !part.isEmpty, part.allSatisfy({ $0.isASCII && $0.isNumber }) else { return nil }
            return Int(part)
        }
        return numbers.count == 3 ? numbers : nil
    }

    static func empty(mode: ProjectMode = .single) -> ProjectDocument {
        ProjectDocument(
            id: UUID(),
            schemaVersion: currentSchemaVersion,
            title: "Untitled",
            goal: "",
            screenName: "",
            preparedBy: "",
            mode: mode,
            images: [],
            annotations: [],
            diffGroups: [],
            zoomInsets: [],
            relations: [],
            correspondences: [],
            directives: [],
            redactions: [],
            verifyImageRef: nil,
            verdicts: [],
            round: 1,
            roundHistory: [],
            exportConfig: .default
        )
    }
}
