import SwiftUI

/// IME 安全な TextField / TextEditor ラッパー。
///
/// SwiftUI の TextField / TextEditor は、上流の `Binding<String>` が入力中に変わると、
/// SwiftUI の再描画で AppKit の `NSTextField` / `NSTextView` 内部にあるマーク済みテキスト
/// （IME 変換中バッファ）を強制上書きする。日本語など IME を使う入力中に発生すると
/// 「変換候補が消える」「文字が重複する」「カーソルが先頭に飛ぶ」といった症状が出る。
///
/// PatchLens では `@Published var project` を 1 文字ごとに mutate するため、Inspector の
/// 任意のテキスト入力中に Form 全体が再描画されてこのバグを踏みやすい。
///
/// 対策: 入力中はローカルの `@State` を真値として扱い、フォーカスを保持している間は
/// 上流からの上書きを無視する。これにより IME バッファが守られる。上流への書き戻しは
/// 入力 Binding の setter 内で同期的に行い、Save が次の描画を待たずに実行されても
/// 最新の入力を参照できるようにする。
/// フォーカスを失った瞬間に上流（必要なら正規化済み）へ同期し、Undo / ファイルを開く
/// などフォーカス外で起きた変更も次に編集を始める前に取り込む。
struct IMEStableTextField: View {
    private let title: String
    @Binding private var text: String
    private let axis: Axis
    private let lineLimit: ClosedRange<Int>?

    /// 値が変わるたびにこの欄へフォーカスを移す（メニューのショートカットから検索欄へ移る用途）。
    private let focusRequest: Int

    @State private var local: String
    @FocusState private var focused: Bool

    init(_ title: String,
         text: Binding<String>,
         axis: Axis = .horizontal,
         lineLimit: ClosedRange<Int>? = nil,
         focusRequest: Int = 0) {
        self.title = title
        self._text = text
        self.axis = axis
        self.lineLimit = lineLimit
        self.focusRequest = focusRequest
        self._local = State(initialValue: text.wrappedValue)
    }

    var body: some View {
        field
            // Form 内の TextField は macOS では内容が trailing 寄せになるため、常に左寄せに固定する。
            .multilineTextAlignment(.leading)
            .focused($focused)
            .onChange(of: text) { _, newUpstream in
                // フォーカス中は IME バッファ保護のため上流からの取り込みを無視する。
                if !focused, local != newUpstream { local = newUpstream }
            }
            .onChange(of: focused) { _, isFocused in
                // フォーカスを失った瞬間に上流（正規化済みなど）へ同期する。
                if !isFocused, local != text { local = text }
            }
            .onChange(of: focusRequest) { _, _ in
                focused = true
            }
    }

    @ViewBuilder
    private var field: some View {
        switch axis {
        case .vertical:
            if let lineLimit {
                TextField(title, text: editingText, axis: .vertical)
                    .lineLimit(lineLimit)
            } else {
                TextField(title, text: editingText, axis: .vertical)
            }
        case .horizontal:
            TextField(title, text: editingText)
        @unknown default:
            TextField(title, text: editingText)
        }
    }

    private var editingText: Binding<String> {
        IMEStableTextBinding.make(local: $local, upstream: $text)
    }
}

/// IME 安全な TextEditor ラッパー（複数行）。挙動は `IMEStableTextField` と同様。
struct IMEStableTextEditor: View {
    @Binding private var text: String
    @State private var local: String
    @FocusState private var focused: Bool
    private let requestFocus: Bool
    private let onFocusConsumed: () -> Void

    init(text: Binding<String>, requestFocus: Bool = false, onFocusConsumed: @escaping () -> Void = {}) {
        self._text = text
        self._local = State(initialValue: text.wrappedValue)
        self.requestFocus = requestFocus
        self.onFocusConsumed = onFocusConsumed
    }

    var body: some View {
        TextEditor(text: IMEStableTextBinding.make(local: $local, upstream: $text))
            .focused($focused)
            .onChange(of: text) { _, newUpstream in
                if !focused, local != newUpstream { local = newUpstream }
            }
            .onChange(of: focused) { _, isFocused in
                if !isFocused, local != text { local = text }
            }
            .onAppear {
                if requestFocus {
                    focused = true
                    onFocusConsumed()
                }
            }
            .onChange(of: requestFocus) { _, shouldFocus in
                if shouldFocus {
                    focused = true
                    onFocusConsumed()
                }
            }
    }
}

/// ユーザー入力だけを同期的に上流へ伝える。上流同期やフォーカス解除による local の更新は
/// この Binding を通さないため、外部更新を古い Binding へ書き戻すフィードバックも起こさない。
enum IMEStableTextBinding {
    static func make(local: Binding<String>, upstream: Binding<String>) -> Binding<String> {
        Binding(
            get: { local.wrappedValue },
            set: { value in
                local.wrappedValue = value
                if upstream.wrappedValue != value {
                    upstream.wrappedValue = value
                }
            }
        )
    }
}
