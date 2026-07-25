import SwiftUI

/// キャンバス移動・リサイズ中に表示されるスマートスナップガイド線
public struct SnapGuide: Identifiable, Equatable {
    public enum Orientation: Equatable {
        case horizontal
        case vertical
    }

    public let id: String
    public let orientation: Orientation
    /// スナップされた直線座標（ビュー座標または画像座標）
    public let position: CGFloat
    /// ガイド線の表示範囲（Min..Max）
    public let start: CGFloat?
    public let end: CGFloat?
    public let isCenter: Bool

    public init(
        id: String = UUID().uuidString,
        orientation: Orientation,
        position: CGFloat,
        start: CGFloat? = nil,
        end: CGFloat? = nil,
        isCenter: Bool = false
    ) {
        self.id = id
        self.orientation = orientation
        self.position = position
        self.start = start
        self.end = end
        self.isCenter = isCenter
    }
}

/// スマートスナップ判定エンジン
public struct SnapEngine {
    public static let defaultSnapThreshold: CGFloat = 6.0

    public struct SnapResult {
        public var snappedRect: CGRect
        public var guides: [SnapGuide]

        public init(snappedRect: CGRect, guides: [SnapGuide]) {
            self.snappedRect = snappedRect
            self.guides = guides
        }
    }

    /// `targetRect`（移動/リサイズ中のビュー座標矩形）を他の `otherRects` や `canvasBounds` と比較し、
    /// 吸着補正後の `snappedRect` および描画用 `guides` を返す。
    public static func snap(
        targetRect: CGRect,
        otherRects: [CGRect],
        canvasBounds: CGRect? = nil,
        threshold: CGFloat = defaultSnapThreshold
    ) -> SnapResult {
        var dx: CGFloat = 0
        var dy: CGFloat = 0
        var minXDiff = threshold + 1
        var minYDiff = threshold + 1
        var guides: [SnapGuide] = []

        // 各 X 軸判定対象: Left (minX), Center (midX), Right (maxX)
        let targetXPoints: [(val: CGFloat, type: SnapType)] = [
            (targetRect.minX, .min),
            (targetRect.midX, .mid),
            (targetRect.maxX, .max)
        ]

        // 各 Y 軸判定対象: Top (minY), Center (midY), Bottom (maxY)
        let targetYPoints: [(val: CGFloat, type: SnapType)] = [
            (targetRect.minY, .min),
            (targetRect.midY, .mid),
            (targetRect.maxY, .max)
        ]

        enum SnapType { case min, mid, max }

        var candidateXGuides: [SnapGuide] = []
        var candidateYGuides: [SnapGuide] = []

        // 比較対象リストを作成（キャンバス境界含む）
        var referenceRects = otherRects
        if let bounds = canvasBounds {
            referenceRects.append(bounds)
        }

        // X軸（垂直ガイド線）のスナップチェック
        for ref in referenceRects {
            let refXPoints: [(val: CGFloat, isCenter: Bool)] = [
                (ref.minX, false),
                (ref.midX, true),
                (ref.maxX, false)
            ]
            for (tVal, _) in targetXPoints {
                for (rVal, isCenter) in refXPoints {
                    let diff = rVal - tVal
                    if abs(diff) <= threshold, abs(diff) < minXDiff {
                        minXDiff = abs(diff)
                        dx = diff
                        let minY = min(targetRect.minY, ref.minY)
                        let maxY = max(targetRect.maxY, ref.maxY)
                        candidateXGuides = [
                            SnapGuide(
                                orientation: .vertical,
                                position: rVal,
                                start: minY,
                                end: maxY,
                                isCenter: isCenter
                            )
                        ]
                    }
                }
            }
        }

        // Y軸（水平ガイド線）のスナップチェック
        for ref in referenceRects {
            let refYPoints: [(val: CGFloat, isCenter: Bool)] = [
                (ref.minY, false),
                (ref.midY, true),
                (ref.maxY, false)
            ]
            for (tVal, _) in targetYPoints {
                for (rVal, isCenter) in refYPoints {
                    let diff = rVal - tVal
                    if abs(diff) <= threshold, abs(diff) < minYDiff {
                        minYDiff = abs(diff)
                        dy = diff
                        let minX = min(targetRect.minX, ref.minX)
                        let maxX = max(targetRect.maxX, ref.maxX)
                        candidateYGuides = [
                            SnapGuide(
                                orientation: .horizontal,
                                position: rVal,
                                start: minX,
                                end: maxX,
                                isCenter: isCenter
                            )
                        ]
                    }
                }
            }
        }

        if minXDiff <= threshold {
            guides.append(contentsOf: candidateXGuides)
        }
        if minYDiff <= threshold {
            guides.append(contentsOf: candidateYGuides)
        }

        let snappedRect = targetRect.offsetBy(dx: dx, dy: dy)
        return SnapResult(snappedRect: snappedRect, guides: guides)
    }
}
