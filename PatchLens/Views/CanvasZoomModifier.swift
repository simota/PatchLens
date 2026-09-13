import SwiftUI
import AppKit

// MARK: - Canvas zoom interactions（スクロールホイール / ピンチ）

extension View {
    /// キャンバスにスクロールホイール（カーソル基準）とピンチ（開始点基準）のズームを付与する。
    /// `onZoom` は (倍率 factor, ビュー座標のアンカー) を受け取り、呼び出し側で containerSize を補って
    /// `viewModel.zoomCanvas(by:around:containerSize:)` を呼ぶ。
    func canvasZoom(_ onZoom: @escaping (CGFloat, CGPoint) -> Void) -> some View {
        modifier(CanvasZoomModifier(onZoom: onZoom))
    }
}

private struct CanvasZoomModifier: ViewModifier {
    let onZoom: (CGFloat, CGPoint) -> Void
    /// ピンチの前回累積倍率。差分 factor（今回 / 前回）を出すために保持する。
    /// `@GestureState` なのでジェスチャ終了・**キャンセル**時に自動で nil へ戻る
    /// （`@State` + onEnded だとキャンセル時にリセットされず、次のピンチ冒頭で倍率が跳ぶ）。
    @GestureState private var lastMagnification: CGFloat?

    func body(content: Content) -> some View {
        content
            // スクロールホイール: カーソル位置を不動点にズーム（AppKit ローカルモニタ）。
            // background 側に置くのは、ローカルモニタが z 順に依存せず機能する一方、
            // ImageRenderer（NSViewRepresentable 非対応）でのスナップショット時に
            // キャンバス描画を覆わないようにするため（前面 overlay だと描画が潰れる）。
            .background(ScrollWheelZoomView(onZoom: onZoom))
            // ピンチ: 開始位置を不動点にズーム。既存 DragGesture と同時成立させる。
            .simultaneousGesture(
                MagnifyGesture()
                    .updating($lastMagnification) { value, state, _ in
                        let factor = value.magnification / (state ?? 1.0)
                        state = value.magnification
                        guard factor.isFinite, factor > 0 else { return }
                        onZoom(factor, value.startLocation)
                    }
            )
    }
}

/// スクロールホイールイベントをカーソル基準ズームへ変換する座標参照ビュー。
/// クリック・ドラッグは下の SwiftUI レイヤーへ素通しし（hitTest=nil）、自身はローカルモニタの
/// 座標変換基準（convert）としてのみ使う。これによりタイトルバー高さや座標反転の手計算を避ける。
private struct ScrollWheelZoomView: NSViewRepresentable {
    let onZoom: (CGFloat, CGPoint) -> Void

    func makeNSView(context: Context) -> ScrollWheelCatcher {
        let view = ScrollWheelCatcher()
        view.onZoom = onZoom
        return view
    }

    func updateNSView(_ nsView: ScrollWheelCatcher, context: Context) {
        nsView.onZoom = onZoom
    }
}

final class ScrollWheelCatcher: NSView {
    var onZoom: ((CGFloat, CGPoint) -> Void)?
    private var monitor: Any?

    /// SwiftUI と同じ左上原点に揃え、convert したローカル座標が DragGesture.location と一致するようにする。
    override var isFlipped: Bool { true }
    /// マウスのクリック・ドラッグは下の SwiftUI レイヤーへ素通しする（座標参照専用ビュー）。
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window == nil {
            removeMonitor()
        } else if monitor == nil {
            monitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { [weak self] event in
                guard let self, let window = self.window, event.window === window else { return event }
                let local = self.convert(event.locationInWindow, from: nil)
                // カーソルがこのキャンバス（パネル）上にあるイベントだけズームに消費する。
                // 横スクロールでクリップされたパネルや非表示の祖先内では消費しない。
                // bounds だけでは画面外へはみ出したパネルがサイドバー上のスクロールも奪う。
                guard !self.isHiddenOrHasHiddenAncestor, self.visibleRect.contains(local) else { return event }
                let delta = event.hasPreciseScrollingDeltas ? event.scrollingDeltaY : event.deltaY
                guard delta != 0 else { return event }
                // 上スクロールで拡大。1 イベントの倍率は穏やかな指数で、急変は ±1.5 にクランプ。
                let factor = min(1.5, max(1.0 / 1.5, exp(delta * 0.0075)))
                self.onZoom?(factor, local)
                return nil
            }
        }
    }

    private func removeMonitor() {
        if let monitor {
            NSEvent.removeMonitor(monitor)
            self.monitor = nil
        }
    }

    deinit { removeMonitor() }
}
