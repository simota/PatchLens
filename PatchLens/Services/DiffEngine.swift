import Foundation
import CoreGraphics

/// 差分検出パラメータ（docs/spec/08 の推奨初期値）。
struct DiffOptions {
    var colorThreshold: Double = 24
    var alphaThreshold: Double = 0.05
    /// 領域として残す最小ピクセル面積（bbox 面積 or 変更ピクセル数）。
    /// 単一の部分セル断片（端の欠片）を捨てられる程度に高くする。
    var minimumArea: Double = 64
    /// 近接コンポーネントを 1 グループに統合する許容ギャップ（px）。
    /// 既定 0: 視覚的に分離したクラスタ（個別のディスク等）を統合しない。
    /// 小さいほど隣接する別変更が分離され、より細粒度・多数の候補が得られる。
    var mergeDistance: Double = 0
    /// グリッドセグメンテーションのセル一辺（px）。小さいほど細粒度。
    /// アンチエイリアス由来の細い「橋」が遠方の領域を連結するのを防ぐため、
    /// ピクセル flood-fill ではなくセル単位で連結成分を取る。
    var cellSize: Double = 8
    /// セルを「アクティブ」と判定するのに必要な変更ピクセル比率（0...1）。
    /// 主たるノイズ除去機構: 孤立ノイズ・1px 幅の橋・淡いグロー（部分被覆）は
    /// この閾値を超えずセルを起こさない。クッキリした solid 変更だけがセルを起こす。
    var minimumCellCoverage: Double = 0.35
    /// 領域の充填率（changedPixels / bboxArea）の下限（0...1）。
    /// 広く淡いグロー変更は bbox が大きいのに変更ピクセルが疎で低密度になるため除外され、
    /// solid なディスク/ブロックは高密度で残る。density が discriminator。
    var minimumDensity: Double = 0.25

    static let `default` = DiffOptions()
}

/// before/after からの差分候補抽出。完全自動分類はせず、高品質な候補を提示する方針。
/// パイプライン: Normalization → Alignment → Pixel Diff → Threshold → Noise Removal → Clustering → Bounding Box
struct DiffEngine {
    func detectDiffs(
        before: CGImage,
        after: CGImage,
        options: DiffOptions = .default
    ) async throws -> [DiffGroup] {
        let analysis = try analyze(before: before, after: after, options: options)
        return makeGroups(
            from: analysis.mask, width: analysis.width, height: analysis.height, options: options
        )
    }

    /// 候補抽出フィルタ（セル被覆率・最小面積・密度）を一切通さない、生の変更画素比率（0...1）。
    /// Conformance 採点の「変化なし」確定側はこれを使う: 1–2px のボーダー変更や極小アイコン
    /// 変更は候補抽出では 0 件に落ちるため、フィルタ後の比率だけで「未変化」と断じると
    /// 実施済みの change 注釈を偽 `.violated` にしてしまう。
    func rawChangedPixelRatio(
        before: CGImage,
        after: CGImage,
        options: DiffOptions = .default
    ) throws -> Double {
        try analyze(before: before, after: after, options: options).rawRatio
    }

    /// `detectDiffs` と `rawChangedPixelRatio` を 1 回の画素取得・マスク計算で同時に返す。
    /// 2 つを別々に呼ぶと同じ画像対を 2 回 RGBA へ描画しマスクも 2 回作るため、両方が要る
    /// Conformance 採点はこちらを使う。結果は個別に呼んだ場合と同一（同じマスクから導出する）。
    func detectDiffsWithRawRatio(
        before: CGImage,
        after: CGImage,
        options: DiffOptions = .default
    ) throws -> (groups: [DiffGroup], rawRatio: Double) {
        let analysis = try analyze(before: before, after: after, options: options)
        let groups = makeGroups(
            from: analysis.mask, width: analysis.width, height: analysis.height, options: options
        )
        return (groups, analysis.rawRatio)
    }

    private struct MaskAnalysis {
        var mask: [Bool]
        var width: Int
        var height: Int
        var rawRatio: Double
    }

    /// 入力検証 → 白背景合成した RGBA 取得 → 変更マスク作成までの共通前処理。
    private func analyze(
        before: CGImage,
        after: CGImage,
        options: DiffOptions
    ) throws -> MaskAnalysis {
        try validate(options)
        guard before.width == after.width, before.height == after.height,
              before.width > 0, before.height > 0 else {
            throw PatchLensError.diffFailed
        }

        let beforePixels = try rgbaPixels(from: before)
        let afterPixels = try rgbaPixels(from: after)
        let (mask, changedCount) = makeChangedMask(
            beforePixels: beforePixels,
            afterPixels: afterPixels,
            options: options
        )
        return MaskAnalysis(
            mask: mask,
            width: before.width,
            height: before.height,
            rawRatio: Double(changedCount) / Double(mask.count)
        )
    }

    private func rgbaPixels(from image: CGImage) throws -> [UInt8] {
        let bytesPerPixel = 4
        let (bytesPerRow, rowOverflow) = image.width.multipliedReportingOverflow(by: bytesPerPixel)
        let (byteCount, countOverflow) = image.height.multipliedReportingOverflow(by: bytesPerRow)
        guard image.width > 0, image.height > 0, !rowOverflow, !countOverflow else {
            throw PatchLensError.diffFailed
        }
        var pixels = [UInt8](repeating: 0, count: byteCount)
        let colorSpace = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()

        // バッファポインタの有効期間内で context の生成〜描画を完結させる
        // （`&pixels` を init に渡すだけでは draw 時点でダングリングになり排他則違反）。
        try pixels.withUnsafeMutableBytes { buffer in
            guard let context = CGContext(
                data: buffer.baseAddress,
                width: image.width,
                height: image.height,
                bitsPerComponent: 8,
                bytesPerRow: bytesPerRow,
                space: colorSpace,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ) else {
                throw PatchLensError.diffFailed
            }
            // アルファを白背景に合成してから比較する（docs/spec/08 Step 1 / Step 3）。
            // 0 初期化のまま描くと透過画素が (0,0,0,0) になり、透過 PNG と白背景のスクショの
            // ように見た目が同じ組でも全面が変更扱いになる（未変更の doNotChange が偽 `.violated`）。
            let bounds = CGRect(x: 0, y: 0, width: image.width, height: image.height)
            context.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
            context.fill(bounds)
            context.draw(image, in: bounds)
        }
        return pixels
    }

    /// 不正な数値を「差分なし」と解釈しない。特にセル被覆率とセル幅は後段で Int 化するため、
    /// NaN / infinity を画素バッファ確保前に拒否して、通常の失敗経路へ戻す。
    private func validate(_ options: DiffOptions) throws {
        guard options.colorThreshold.isFinite, options.colorThreshold >= 0,
              options.alphaThreshold.isFinite, (0...1).contains(options.alphaThreshold),
              options.minimumArea.isFinite, options.minimumArea >= 0,
              options.mergeDistance.isFinite, options.mergeDistance >= 0,
              options.cellSize.isFinite, options.cellSize > 0,
              options.minimumCellCoverage.isFinite, (0...1).contains(options.minimumCellCoverage),
              options.minimumDensity.isFinite, (0...1).contains(options.minimumDensity) else {
            throw PatchLensError.diffFailed
        }
    }

    /// 変更マスクと変更画素数を返す。
    ///
    /// 判定式は「RGB ユークリッド距離 `sqrt(Δr²+Δg²+Δb²) > colorThreshold` または
    /// `|Δa| / 255 > alphaThreshold`」。Δ は 8bit 整数差なので二乗和 D は 0...195075 の整数で、
    /// Double でも厳密に表せる。IEEE 754 の `sqrt` と除算は正しく丸められ単調なので、
    /// 判定が真になる D（|Δa|）の集合は「ある整数以上」の区間になる。その境界を元と同じ式で
    /// 一度だけ求め、画素ごとの sqrt / 浮動小数変換を整数比較に置き換える（判定結果はビット単位で同一）。
    private func makeChangedMask(
        beforePixels: [UInt8],
        afterPixels: [UInt8],
        options: DiffOptions
    ) -> (mask: [Bool], changedCount: Int) {
        let pixelCount = beforePixels.count / 4
        var mask = [Bool](repeating: false, count: pixelCount)
        let minimumColorDistanceSquared = Self.minimumExceedingColorDistanceSquared(options.colorThreshold)
        let minimumAlphaDelta = Self.minimumExceedingAlphaDelta(options.alphaThreshold)
        var changedCount = 0

        beforePixels.withUnsafeBufferPointer { before in
            afterPixels.withUnsafeBufferPointer { after in
                mask.withUnsafeMutableBufferPointer { maskBuffer in
                    for pixelIndex in 0..<pixelCount {
                        let offset = pixelIndex * 4
                        let redDelta = Int(before[offset]) - Int(after[offset])
                        let greenDelta = Int(before[offset + 1]) - Int(after[offset + 1])
                        let blueDelta = Int(before[offset + 2]) - Int(after[offset + 2])
                        // rgbaPixels が白背景に合成済みのため、透明度の差は RGB 距離に現れる。
                        // alpha 成分は常に不透明となり、この判定は合成前のバッファを渡された場合の保険として残す。
                        let alphaDelta = abs(Int(before[offset + 3]) - Int(after[offset + 3]))
                        let distanceSquared = redDelta * redDelta + greenDelta * greenDelta + blueDelta * blueDelta

                        let changed = distanceSquared >= minimumColorDistanceSquared
                            || alphaDelta >= minimumAlphaDelta
                        maskBuffer[pixelIndex] = changed
                        if changed { changedCount += 1 }
                    }
                }
            }
        }

        return (mask, changedCount)
    }

    /// RGB 差の二乗和 D の取り得る最大値（255² × 3）。
    private static let maximumColorDistanceSquared = 255 * 255 * 3

    /// `sqrt(Double(D)) > threshold` を満たす最小の整数 D（どれも満たさなければ最大値 + 1）。
    /// 判定式は makeChangedMask の旧実装と同一で、sqrt の単調性により二分探索できる。
    static func minimumExceedingColorDistanceSquared(_ threshold: Double) -> Int {
        var low = 0
        var high = maximumColorDistanceSquared + 1
        while low < high {
            let mid = (low + high) / 2
            if sqrt(Double(mid)) > threshold {
                high = mid
            } else {
                low = mid + 1
            }
        }
        return low
    }

    /// `Double(Δa) / 255.0 > threshold` を満たす最小の整数 Δa（どれも満たさなければ 256）。
    static func minimumExceedingAlphaDelta(_ threshold: Double) -> Int {
        for delta in 0...255 where Double(delta) / 255.0 > threshold {
            return delta
        }
        return 256
    }

    /// グリッドセグメンテーションでグループ化する。
    /// 1. 画像を cellSize 四方のセルに分割し、各セルの変更ピクセル数を数える。
    /// 2. 変更比率が minimumCellCoverage 以上のセルを「アクティブ」とする（端セルは実ピクセル数で判定）。
    /// 3. アクティブセル上で 4 近傍連結成分を取る（細いノイズ橋はセルを起こさないため分離が保たれる）。
    /// 4. 既存の mergeComponents で近接成分を gap 統合（mergeDistance は px）。
    /// 5. 各成分の bounding box / 変更ピクセル数を集計し、minimumArea でフィルタする。
    private func makeGroups(
        from changedMask: [Bool],
        width: Int,
        height: Int,
        options: DiffOptions
    ) -> [DiffGroup] {
        // 画像より大きいセルは画像全体を 1 セルにする。Int 化前の制限により、有限だが
        // Int.max より大きい設定値もオーバーフローせず同じ意味で扱える。
        let cellSize = max(1, Int(min(options.cellSize.rounded(), Double(max(width, height)))))
        let cols = (width - 1) / cellSize + 1
        let rows = (height - 1) / cellSize + 1

        // 各セルの変更ピクセル数とアクティブ判定。
        var changedInCell = [Int](repeating: 0, count: cols * rows)
        for y in 0..<height {
            let rowBase = y * width
            let cellRow = y / cellSize
            for x in 0..<width where changedMask[rowBase + x] {
                changedInCell[cellRow * cols + x / cellSize] += 1
            }
        }

        var active = [Bool](repeating: false, count: cols * rows)
        for cellRow in 0..<rows {
            let cellPixelHeight = min(cellSize, height - cellRow * cellSize)
            for cellCol in 0..<cols {
                let cellPixelWidth = min(cellSize, width - cellCol * cellSize)
                let cellPixelCount = cellPixelWidth * cellPixelHeight
                let cellIndex = cellRow * cols + cellCol
                let required = Int(ceil(options.minimumCellCoverage * Double(cellPixelCount)))
                active[cellIndex] = changedInCell[cellIndex] >= max(1, required)
            }
        }

        // アクティブセル上の 4 近傍連結成分。
        var visited = [Bool](repeating: false, count: cols * rows)
        var components: [Component] = []
        for cellIndex in active.indices where active[cellIndex] && !visited[cellIndex] {
            let component = floodFillCells(
                start: cellIndex, active: active, visited: &visited,
                cols: cols, rows: rows, cellSize: cellSize,
                width: width, height: height, changedInCell: changedInCell
            )
            components.append(component)
        }

        let merged = mergeComponents(components, mergeDistance: options.mergeDistance)

        return merged
            // 面積フィルタ: 単一部分セルの断片（端の欠片）を捨てる。
            .filter { Double($0.area) >= options.minimumArea || Double($0.pixelCount) >= options.minimumArea }
            // 密度フィルタ（主たる改善）: 広く淡いグロー（低密度 bbox）を除外し、
            // solid なディスク/ブロック（高密度）を残す。density = changedPixels / bboxArea。
            .filter { Double($0.pixelCount) / Double(max(1, $0.area)) >= options.minimumDensity }
            .enumerated().map { offset, component in
                let density = min(1, Double(component.pixelCount) / Double(max(1, component.area)))
                return DiffGroup(
                    id: "D\(offset + 1)",
                    status: .candidate,
                    beforeRect: component.rectValue,
                    afterRect: component.rectValue,
                    diffPixels: component.pixelCount,
                    classification: "changed",
                    confidence: density
                )
            }
    }

    /// アクティブセルの 4 近傍 flood-fill。bounding box はセル群のピクセル矩形の和、
    /// pixelCount は成分内セルの実変更ピクセル数の合計。
    private func floodFillCells(
        start: Int,
        active: [Bool],
        visited: inout [Bool],
        cols: Int,
        rows: Int,
        cellSize: Int,
        width: Int,
        height: Int,
        changedInCell: [Int]
    ) -> Component {
        var stack = [start]
        visited[start] = true
        func visit(_ neighbor: Int) {
            if active[neighbor] && !visited[neighbor] {
                visited[neighbor] = true
                stack.append(neighbor)
            }
        }

        var minCol = start % cols
        var maxCol = minCol
        var minRow = start / cols
        var maxRow = minRow
        var pixelCount = 0

        while let cellIndex = stack.popLast() {
            let col = cellIndex % cols
            let row = cellIndex / cols
            pixelCount += changedInCell[cellIndex]
            minCol = min(minCol, col)
            maxCol = max(maxCol, col)
            minRow = min(minRow, row)
            maxRow = max(maxRow, row)

            // 近傍の走査順（左・右・上・下）は stack の積み順を通じて結果に影響しないが、
            // 旧実装と同じ順序を保つ。セルごとの一時配列は確保しない。
            if col > 0 { visit(cellIndex - 1) }
            if col + 1 < cols { visit(cellIndex + 1) }
            if row > 0 { visit(cellIndex - cols) }
            if row + 1 < rows { visit(cellIndex + cols) }
        }

        // セル境界 → ピクセル境界へ変換し、画像範囲にクランプする。
        let minX = minCol * cellSize
        let minY = minRow * cellSize
        let maxX = min(width - 1, (maxCol + 1) * cellSize - 1)
        let maxY = min(height - 1, (maxRow + 1) * cellSize - 1)
        return Component(minX: minX, minY: minY, maxX: maxX, maxY: maxY, pixelCount: pixelCount)
    }

    private func mergeComponents(_ components: [Component], mergeDistance: Double) -> [Component] {
        var merged: [Component] = []

        for component in components {
            if let index = merged.firstIndex(where: { $0.isNear(component, distance: mergeDistance) }) {
                merged[index] = merged[index].union(component)
            } else {
                merged.append(component)
            }
        }

        var didMerge = true
        while didMerge {
            didMerge = false
            outer: for leftIndex in merged.indices {
                for rightIndex in merged.indices where rightIndex > leftIndex {
                    if merged[leftIndex].isNear(merged[rightIndex], distance: mergeDistance) {
                        merged[leftIndex] = merged[leftIndex].union(merged[rightIndex])
                        merged.remove(at: rightIndex)
                        didMerge = true
                        break outer
                    }
                }
            }
        }

        return merged
    }

    private struct Component {
        var minX: Int
        var minY: Int
        var maxX: Int
        var maxY: Int
        var pixelCount: Int

        var area: Int {
            (maxX - minX + 1) * (maxY - minY + 1)
        }

        var rectValue: RectValue {
            RectValue(
                x: CGFloat(minX),
                y: CGFloat(minY),
                width: CGFloat(maxX - minX + 1),
                height: CGFloat(maxY - minY + 1)
            )
        }

        func union(_ other: Component) -> Component {
            Component(
                minX: min(minX, other.minX),
                minY: min(minY, other.minY),
                maxX: max(maxX, other.maxX),
                maxY: max(maxY, other.maxY),
                pixelCount: pixelCount + other.pixelCount
            )
        }

        func isNear(_ other: Component, distance: Double) -> Bool {
            let xGap = max(0, max(minX, other.minX) - min(maxX, other.maxX) - 1)
            let yGap = max(0, max(minY, other.minY) - min(maxY, other.maxY) - 1)
            return Double(max(xGap, yGap)) <= distance
        }
    }
}
