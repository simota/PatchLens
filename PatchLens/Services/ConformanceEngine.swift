import Foundation
import CoreGraphics

/// 領域単位の Conformance 判定エンジン（Conformance Pass フェーズ3）。
///
/// 注釈ごとに baseline / verify を「その注釈の矩形」に切り出し（Image Coordinate）、
/// アライメント推定オフセットで verify 側を補正した上で changedPixelRatio を計算し、
/// 注釈種別に応じた verdict を返す。**全画像クラスタリングではなく領域スコープ**。
///
/// ガードレール（load-bearing）:
///   - アライメント信頼度が `AlignmentEstimator.minimumConfidence` 未満 → 全領域 `.unclear`。
///   - 変化比率が曖昧帯（lowerRatio..upperRatio）→ `.unclear`。
///   いずれも決して偽陽性の `.violated` を出さない。
struct ConformanceEngine {

    /// 判定の比率しきい値。`DiffEngine`/`DiffOptions` の colorThreshold を流用して
    /// changedPixelRatio を出し、その比率を以下の帯で解釈する。
    struct Thresholds {
        /// これ以下は「変化なし」とみなす（doNotChange の満足／change の違反側）。
        var lowerRatio: Double = 0.02
        /// これ以上は「変化あり」とみなす（change の満足／doNotChange の違反側）。
        var upperRatio: Double = 0.10
        static let `default` = Thresholds()
    }

    private let diffEngine: DiffEngineProtocol
    private let diffOptions: DiffOptions
    private let thresholds: Thresholds

    init(
        diffEngine: DiffEngineProtocol = DiffEngine(),
        diffOptions: DiffOptions = .default,
        thresholds: Thresholds = .default
    ) {
        self.diffEngine = diffEngine
        self.diffOptions = diffOptions
        self.thresholds = thresholds
    }

    // MARK: - Grading

    /// 全注釈を採点する。`change` 注釈と `doNotChange` 注釈の両方を対象にする。
    /// rect を持たない注釈はスキップする（採点できない）。
    func grade(
        annotations: [Annotation],
        baseline: CGImage,
        verify: CGImage,
        alignment: AlignmentResult
    ) async throws -> [ConformanceVerdict] {
        var verdicts: [ConformanceVerdict] = []
        for annotation in annotations {
            guard let region = region(for: annotation) else { continue }
            let verdict = try await gradeOne(
                annotation: annotation, region: region,
                baseline: baseline, verify: verify, alignment: alignment
            )
            verdicts.append(verdict)
        }
        return verdicts
    }

    // MARK: - Single-region grading

    private func gradeOne(
        annotation: Annotation,
        region: RectValue,
        baseline: CGImage,
        verify: CGImage,
        alignment: AlignmentResult
    ) async throws -> ConformanceVerdict {
        // ratios が nil = 領域を採点できない（重なり不足・切り出し不能）。
        // この場合は変化量を観測できていないので、決して violated を出してはならない。
        let ratios = try await changedPixelRatio(
            region: region, baseline: baseline, verify: verify, alignment: alignment
        )

        let verdict = decideVerdict(
            doNotChange: annotation.doNotChange,
            ratios: ratios,
            confidence: alignment.confidence,
            scale: alignment.scale
        )

        return ConformanceVerdict(
            annotationID: annotation.id,
            verdict: verdict,
            // 採点不能のときは根拠値を持たないため 0 を記録する（verdict は .unclear）。
            changedPixelRatio: ratios?.filtered ?? 0,
            source: .auto
        )
    }

    /// 採点に使う 2 系統の変更画素比率。
    /// - `filtered`: DiffEngine の候補抽出（セル被覆率・面積・密度フィルタ）後の比率。
    ///   ノイズ・AA を除いた「確かな変化」の見積もり。**「変化あり」確定はこちらで行う**。
    /// - `raw`: フィルタ前の生 popcount 比率。1–2px のボーダー変更などフィルタに落ちる
    ///   実変化も拾う上限見積もり。**「変化なし」確定はこちらで行う**。
    /// この非対称により、どちら向きの偽 `.violated` も出さない（never-false-violated）。
    typealias ChangeRatios = (raw: Double, filtered: Double)

    /// resample するか等寸 fast-path を使うかの分岐に使う scale 近傍幅。
    /// scale がこの範囲内（±0.01 of 1.0）なら従来の等寸クロップ採点を使い、
    /// 同一倍率入力の挙動をバイト単位で不変に保つ（resample を一切挟まない）。
    /// **verdict のゲートには使わない**（§1.5: ゲートは maxScaleRatio キャップ）。
    private static let scaleEpsilon: Double = 0.01

    /// スケール差の上限キャップ（§1.5）。`1/maxScaleRatio < s < maxScaleRatio` の外は
    /// 補間が信頼できないため採点を放棄して `.unclear` に倒す。標準 Retina（s=2.0）は内側。
    static let maxScaleRatio: Double = 2.5

    /// verdict 規則 + ガードレール。
    /// confidence 不足・スケール差キャップ超過・曖昧帯・採点不能（ratios==nil）では必ず `.unclear`
    /// （偽陽性 `.violated` を出さない）。
    private func decideVerdict(doNotChange: Bool, ratios: ChangeRatios?, confidence: Double, scale: Double) -> Verdict {
        // ガードレール 1: アライメント信頼度不足は無条件に unclear。FIRST のまま。
        guard confidence >= AlignmentEstimator.minimumConfidence else { return .unclear }

        // ガードレール 1.5: スケール差キャップ（§1.5）。`1/maxScaleRatio < s < maxScaleRatio`
        // の外（s=0.4 や s=3.0 など極端な差）は補間が信頼できないため unclear。
        // キャップ内なら scale-aware resampling が等寸ペアを作り changedPixelRatio で採点する
        // （resample 失敗・重なり喪失は changedPixelRatio が nil を返し下のガードレール 1b で unclear）。
        // ここでは scale を verdict ゲートには使わず、ratio ベースの論理に委ねる。
        guard (1.0 / Self.maxScaleRatio) < scale, scale < Self.maxScaleRatio else { return .unclear }

        // ガードレール 1b: 採点不能（重なり不足・切り出し不能・resample 失敗）は unclear。
        // ratio==0 ではなく nil を返すことで「真に未変化」と「観測不能」を区別する。
        // これがないと、観測不能を ratio 0=未変化とみなし change 注釈を偽 violated にしてしまう。
        guard let ratios else { return .unclear }

        // 非対称判定（never-false-violated を両方向で保証）:
        // - 「変化あり」確定はノイズ除去済みの filtered（doNotChange を AA ノイズで violated にしない）。
        // - 「変化なし」確定は生の raw（フィルタに落ちる 1–2px の実変更を「未実施」と断じて
        //   change 注釈を violated にしない）。
        // raw > lower かつ filtered < upper の組み合わせは確証がないので曖昧帯 = unclear。
        let changed: Bool
        if ratios.filtered >= thresholds.upperRatio {
            changed = true
        } else if ratios.raw <= thresholds.lowerRatio {
            changed = false
        } else {
            // ガードレール 2: 曖昧帯は unclear（violated にしない）。
            return .unclear
        }

        if doNotChange {
            // doNotChange: 変化なし=満足、変化あり=違反。
            return changed ? .violated : .satisfied
        } else {
            // change: 変化あり=満足、変化なし=違反。
            return changed ? .satisfied : .violated
        }
    }

    // MARK: - Region pixel diff

    /// 領域を baseline / verify から同一寸法で切り出し、changedPixelRatio（0...1）を返す。
    /// DiffEngine は等寸入力を要求するため、両クロップを同じ整数矩形に正規化する。
    /// **採点不能（重なり不足・切り出し不能・採点対象が小さすぎる）の場合は `nil`** を返し、
    /// 呼び出し側で `.unclear` に倒す（ratio 0=「未変化」と混同して偽 `.violated` を出さないため）。
    private func changedPixelRatio(
        region: RectValue,
        baseline: CGImage,
        verify: CGImage,
        alignment: AlignmentResult
    ) async throws -> ChangeRatios? {
        // baseline 側のクロップ矩形（画像境界にクランプ）。
        let baseRect = integerRect(region, within: baseline)
        guard baseRect.width > 0, baseRect.height > 0 else { return nil }

        // s≈1.0（許容 ±scaleEpsilon の内側）は従来の等寸 fast path に倒す
        // （同一倍率入力の挙動をバイト単位で不変に保つため）。resample を一切挟まない。
        if abs(alignment.scale - 1.0) <= Self.scaleEpsilon {
            return try await sameScaleChangedPixelRatio(
                baseRect: baseRect, baseline: baseline, verify: verify, alignment: alignment
            )
        }

        // s≠1.0: scale-aware path（§1.5）。
        // ----- 座標規約（AlignmentEstimator 由来）-----
        // alignment.scale = verify 密度 / baseline 密度（verify は scale× 密）。
        // alignment.offset は baseline 実ピクセル単位の平行移動で、規約
        //   baseline(x,y) ↔ verify((x − offset)·scale)  ＝  verify 原点 = scale·(baseline 原点 − offset)
        // に一般化される（§15 step1 の同倍率規約 baseline(p)↔verify(p−offset) を scale で拡張）。
        // よって baseline 領域 w を verify 側へ写すと領域は scale·w（verify ピクセル）になる。
        return try await scaledChangedPixelRatio(
            baseRect: baseRect, baseline: baseline, verify: verify, alignment: alignment
        )
    }

    /// 等寸（s≈1.0）採点。歴史的挙動をバイト単位で保つ fast path（resample なし）。
    private func sameScaleChangedPixelRatio(
        baseRect: (minX: Int, minY: Int, width: Int, height: Int),
        baseline: CGImage,
        verify: CGImage,
        alignment: AlignmentResult
    ) async throws -> ChangeRatios? {
        let requestedArea = baseRect.width * baseRect.height

        // verify 側は registration 規約 baseline(p) ≡ verify(p − offset) に従い、
        // 同じ baseline 矩形を −offset だけずらした位置から、baseRect と同寸で切り出す。
        let verifyOriginX = baseRect.minX - Int(alignment.offset.x.rounded())
        let verifyOriginY = baseRect.minY - Int(alignment.offset.y.rounded())
        let verifyRect = CGRect(
            x: verifyOriginX, y: verifyOriginY,
            width: baseRect.width, height: baseRect.height
        )

        // verify 矩形が画像外に出る場合、共通の重なり矩形へ両側を揃える。
        // 重なりが消失すれば採点不能 → nil。
        guard let (baseCropRect, verifyCropRect) = clampedPair(
            baseRect: baseRect, verifyRect: verifyRect, verify: verify
        ) else { return nil }

        // 重なりが要求領域の一定割合を切るほど縮んだら、その採点は信頼できない → nil。
        // （offset が領域を大きく押し出した残りの細片で「未変化」と誤判定しないため。）
        let overlapArea = Int(baseCropRect.width) * Int(baseCropRect.height)
        guard requestedArea > 0,
              Double(overlapArea) / Double(requestedArea) >= Self.minimumOverlapFraction else {
            return nil
        }

        guard let baseCrop = baseline.cropping(to: baseCropRect),
              let verifyCrop = verify.cropping(to: verifyCropRect) else {
            // 切り出し不能は採点不能。
            return nil
        }

        return try await diffRatio(baseCrop: baseCrop, verifyCrop: verifyCrop)
    }

    /// scale-aware 採点（§1.5, judge CRITICAL-1 修正版）。
    ///
    /// **単一の共有 sub-pixel registration** を使う。verify 窓と baseline 窓を独立に丸めると
    /// （旧実装）両者の幅比が scale からずれ、resample の per-output cellwidth が scale と一致しなくなり、
    /// far-edge に向かって per-column の registration drift が線形に蓄積、faithful な内容でも偽差分を
    /// 捏造して偽 `.violated` を出していた（fractional scale ∧ fractional offset で発現）。
    ///
    /// 修正の不変条件: baseline 出力列 j（0..bW-1）に対応する verify 座標は **厳密に**
    ///   verify_x(j) = scale·(bMinX + j − offset.x)
    /// であること（y も同様）。これを満たすため、まず baseline crop を確定し、その crop を同一アフィン
    /// で verify 空間へ写したサブピクセル原点 + cellwidth=scale を resample 変換へ直接渡す
    /// （verify を整数クロップしてから独立比で伸縮、はしない）。
    ///
    /// 残余不確実性（要求 verify 領域が画像外・overlap 不足・resample 失敗・面積 0）はすべて nil（→ .unclear）。
    private func scaledChangedPixelRatio(
        baseRect: (minX: Int, minY: Int, width: Int, height: Int),
        baseline: CGImage,
        verify: CGImage,
        alignment: AlignmentResult
    ) async throws -> ChangeRatios? {
        let scale = alignment.scale
        let offX = Double(alignment.offset.x)
        let offY = Double(alignment.offset.y)
        let requestedBaseArea = baseRect.width * baseRect.height
        guard requestedBaseArea > 0 else { return nil }

        // 1. baseline crop を確定（baseRect は既に baseline 境界へクランプ済みの整数矩形）。
        //    必要 verify 領域 = [scale·(bMinX − offX), scale·(bMaxX − offX)] × (y も同様) が
        //    verify 画像内に収まらない場合、baseline crop を共通 overlap（baseline 空間）まで縮める。
        //    verify 内に写る baseline x の範囲は: x/scale が [0, verify.width] → x ∈ [offX, verify.width/scale + offX]。
        let baseLo = baseRect.minX
        let baseHi = baseRect.minX + baseRect.width
        // verify 内に収まる baseline x 範囲（連続）。
        let feasibleMinXf = offX
        let feasibleMaxXf = Double(verify.width) / scale + offX
        let bMinX = max(baseLo, Int(feasibleMinXf.rounded(.up)))
        let bMaxX = min(baseHi, Int(feasibleMaxXf.rounded(.down)))

        let baseLoY = baseRect.minY
        let baseHiY = baseRect.minY + baseRect.height
        let feasibleMinYf = offY
        let feasibleMaxYf = Double(verify.height) / scale + offY
        let bMinY = max(baseLoY, Int(feasibleMinYf.rounded(.up)))
        let bMaxY = min(baseHiY, Int(feasibleMaxYf.rounded(.down)))

        let bW = bMaxX - bMinX
        let bH = bMaxY - bMinY
        guard bW > 0, bH > 0 else { return nil }

        // overlap（baseline 空間）が要求領域の一定割合を満たすこと。下回れば採点不能 → nil。
        guard Double(bW * bH) / Double(requestedBaseArea) >= Self.minimumOverlapFraction else {
            return nil
        }

        let baseCropRect = CGRect(x: bMinX, y: bMinY, width: bW, height: bH)
        guard let baseCrop = baseline.cropping(to: baseCropRect) else { return nil }

        // 2/3. baseline crop を共有アフィンで verify 空間へ写し、サブピクセル原点 + cellwidth=scale で
        //      verify を bW×bH へ resample する。verify 出力列 j のサンプル座標は厳密に
        //      scale·(bMinX + j − offX)（per-cell step = scale）。
        let verifyOriginXf = scale * (Double(bMinX) - offX)
        let verifyOriginYf = scale * (Double(bMinY) - offY)
        guard let verifyCrop = resampleVerify(
            verify,
            outputWidth: bW, outputHeight: bH,
            verifyOriginX: verifyOriginXf, verifyOriginY: verifyOriginYf,
            cellWidth: scale
        ) else {
            return nil
        }

        return try await diffRatio(baseCrop: baseCrop, verifyCrop: verifyCrop)
    }

    /// 等寸ペア（baseCrop / verifyCrop）に DiffEngine をかけ、raw / filtered の
    /// changedPixelRatio（0...1）を返す。寸法不整合・面積 0 は nil（→ .unclear）。
    private func diffRatio(baseCrop: CGImage, verifyCrop: CGImage) async throws -> ChangeRatios? {
        // DiffEngine は等寸ペアを要求する。resample 後もこの不変条件を満たすことを確認。
        guard baseCrop.width == verifyCrop.width,
              baseCrop.height == verifyCrop.height else {
            return nil
        }

        let regionArea = baseCrop.width * baseCrop.height
        guard regionArea > 0 else { return nil }

        let groups = try await diffEngine.detectDiffs(
            before: baseCrop, after: verifyCrop, options: diffOptions
        )
        let changedPixels = groups.reduce(0) { $0 + $1.diffPixels }
        let filtered = min(1.0, Double(changedPixels) / Double(regionArea))
        // raw（フィルタ前）は DiffEngine 具象実装の生 popcount。プロトコル注入の別実装
        //（テストスタブ等）では filtered を上限見積もりとして流用する。
        let raw: Double
        if let engine = diffEngine as? DiffEngine {
            raw = try engine.rawChangedPixelRatio(before: baseCrop, after: verifyCrop, options: diffOptions)
        } else {
            raw = filtered
        }
        return (raw: raw, filtered: filtered)
    }

    /// 採点に最低限必要な「要求領域に対する重なり面積の割合」。
    /// これを下回る重なりしか得られない（offset が領域を大きく押し出した）場合は採点不能とする。
    private static let minimumOverlapFraction: Double = 0.5

    // MARK: - Geometry helpers

    /// 採点対象の矩形（Image Coordinate）。beforeAfter は afterRect 優先、無ければ targetRect、
    /// それも無ければ beforeRect にフォールバックする。
    ///
    /// `type == .remove` の正準形（`SampleProjectGeneratorTests` の A3 参照）は
    /// `beforeRect` のみを持ち `afterRect`/`targetRect` は nil（除去後の要素に「after 側の位置」は
    /// 定義できないため）。beforeRect フォールバックが無いと、この最も代表的な remove 注釈の形が
    /// 常に採点対象から無言で脱落し、Conformance Pass が「削除されたか」を一切検証できなくなる
    /// （`.unclear` にすら倒れず verdicts 配列自体に現れないため、conformance.md/unclearRate/
    /// exit code のいずれにも痕跡が残らない）。beforeRect はその要素が存在した唯一の既知の矩形
    /// なので、その領域を baseline(after)/verify で比較すること自体は他の注釈と同じロジックで健全。
    private func region(for annotation: Annotation) -> RectValue? {
        annotation.afterRect ?? annotation.targetRect ?? annotation.beforeRect
    }

    /// RectValue を整数 CGRect 化し、画像境界にクランプする。
    private func integerRect(_ rect: RectValue, within image: CGImage) -> (minX: Int, minY: Int, width: Int, height: Int) {
        let minX = max(0, Int(rect.x.rounded(.down)))
        let minY = max(0, Int(rect.y.rounded(.down)))
        let maxX = min(image.width, Int((rect.x + rect.width).rounded(.up)))
        let maxY = min(image.height, Int((rect.y + rect.height).rounded(.up)))
        return (minX, minY, max(0, maxX - minX), max(0, maxY - minY))
    }

    /// baseRect と verifyRect を verify 画像の境界に対して共通の重なりへ揃える。
    /// 両者は同寸のままオフセットだけ異なるので、はみ出し分を双方から同量削る。
    private func clampedPair(
        baseRect: (minX: Int, minY: Int, width: Int, height: Int),
        verifyRect: CGRect,
        verify: CGImage
    ) -> (CGRect, CGRect)? {
        var bx = baseRect.minX, by = baseRect.minY
        var vx = Int(verifyRect.minX), vy = Int(verifyRect.minY)
        var w = baseRect.width, h = baseRect.height

        // 左/上のはみ出しを削る。
        if vx < 0 { let d = -vx; vx += d; bx += d; w -= d }
        if vy < 0 { let d = -vy; vy += d; by += d; h -= d }
        // 右/下のはみ出しを削る。
        if vx + w > verify.width { w -= (vx + w - verify.width) }
        if vy + h > verify.height { h -= (vy + h - verify.height) }

        guard w > 0, h > 0 else { return nil }
        let baseCrop = CGRect(x: bx, y: by, width: w, height: h)
        let verifyCrop = CGRect(x: vx, y: vy, width: w, height: h)
        return (baseCrop, verifyCrop)
    }

    // MARK: - Resampling (§1.5 scale-aware, shared sub-pixel registration)

    /// verify CGImage を `outputWidth × outputHeight` の baseline 寸法へ resample する。
    /// **単一の共有アフィン**を CTM に設定し、出力セル j のサンプル verify 座標が厳密に
    ///   verify_x(j) = verifyOriginX + cellWidth · j      （cellWidth = scale）
    /// となるようにする（y も同様）。verify を独立に整数クロップして別比で伸縮する旧経路は使わない。
    ///
    /// アフィン導出（CGContext は左下原点・point 単位）:
    ///   出力 dest 座標 dx と verify ピクセル座標 vx の対応は vx = verifyOriginX + cellWidth · dx。
    ///   逆に dx = (vx − verifyOriginX) / cellWidth。
    ///   verify 画像はその bounds (0,0,Wv,Hv) に描かれるので、image→dest の変換は
    ///   scale(1/cellWidth) → translate(−verifyOriginX/cellWidth) で与えられる。
    ///   y は CGImage(上原点) と CGContext(下原点) の反転を吸収するため、verify 上端からの距離で写す。
    /// コンテキスト生成不能・寸法 0 のときは `nil`（呼び出し側で .unclear に倒す）。
    private func resampleVerify(
        _ verify: CGImage,
        outputWidth: Int, outputHeight: Int,
        verifyOriginX: Double, verifyOriginY: Double,
        cellWidth: Double
    ) -> CGImage? {
        guard outputWidth > 0, outputHeight > 0, cellWidth > 0 else { return nil }

        // DiffEngine の rgbaPixels と整合する RGBA8（premultipliedLast）固定の出力空間。
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let bitmapInfo = CGImageAlphaInfo.premultipliedLast.rawValue
        guard let context = CGContext(
            data: nil,
            width: outputWidth,
            height: outputHeight,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: colorSpace,
            bitmapInfo: bitmapInfo
        ) else {
            return nil
        }

        // 補間品質: 常に nearest（.none）。共有アフィンによりサンプリング座標は厳密に
        //   verify_coord(j) = verifyOrigin + cellWidth·j
        // なので、nearest は各出力セルでその座標に最も近い verify 実ピクセルを取り、faithful な
        // 内容（同一コンテンツの scale 差のみ）を補間カーネル由来の混色なしに復元する。
        //
        // judge MEDIUM-1 の結論どおり、shared-registration が exact になったため `.high` の
        // 二系統（exact-integer は .none / 非整数は .high）分岐は不要になり廃止した。`.high` は
        // 非整数比で高周波テクスチャの境界を area-averaging/bilinear で混色し、faithful な内容でも
        // 中間色を作って colorThreshold を越える偽差分＝偽 `.violated` を生む（旧バグの本質）。
        // exact-integer downscale（標準 Retina s=2.0, offset=0）でも nearest は整数ブロックの
        // 代表画素を厳密復元するので無回帰（scale=2.0 系テストで確認）。registration がアフィンで
        // 厳密なので per-column drift も生じない。残る微小な位相誤差は曖昧帯ガードレールが吸収する。
        context.interpolationQuality = .none

        // 共有アフィン: verify ピクセル空間 → dest（top-left 原点）空間。
        // 目標: 出力セル j のサンプル verify 座標 = verifyOrigin + cellWidth · j（x, y 同じ規約）。
        // 等価に、verify 画像座標 v は dest 座標 d = (v − verifyOrigin)/cellWidth に写る。
        //
        // CGContext は下原点・`draw(image,in:)` は image を矩形に収めつつ上向き表示になるよう
        // 内部で上下反転する。x/y を同一規約で扱うため、まず context を top-left 原点系へ変換し
        //（y 反転を一度だけ明示）、その top-left 空間で verify を 1/cellWidth 倍に縮小し、
        // verifyOrigin/cellWidth だけ平行移動した位置に top-down で描く。
        let invCell = 1.0 / cellWidth
        context.translateBy(x: 0, y: CGFloat(outputHeight))
        context.scaleBy(x: 1, y: -1)                                   // → top-left 原点系
        context.translateBy(x: CGFloat(-verifyOriginX * invCell),
                            y: CGFloat(-verifyOriginY * invCell))      // verifyOrigin を dest 原点へ
        context.scaleBy(x: CGFloat(invCell), y: CGFloat(invCell))      // cellWidth=scale で縮小
        // verify(top-down) を等倍で描く。draw の内部反転を相殺するため上下反転して配置。
        context.translateBy(x: 0, y: CGFloat(verify.height))
        context.scaleBy(x: 1, y: -1)
        context.draw(verify, in: CGRect(x: 0, y: 0, width: verify.width, height: verify.height))
        return context.makeImage()
    }
}
