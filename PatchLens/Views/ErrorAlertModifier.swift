import SwiftUI

// MARK: - Error alert（単純な「失敗メッセージ1件 -> alert」パターンの共通化）

extension View {
    /// `message` が non-nil の間だけ表示される単純なエラー alert を付与する。
    /// OK で閉じると message を nil へ戻す。ToolbarView / InspectorView+DiffDetection で
    /// 構造が同一の `.alert` が複数回書かれていたため、文言（ボタン名・書式）が
    /// 呼び出し側ごとに divergent しないよう一本化する。
    func errorAlert(_ title: String, message: Binding<String?>) -> some View {
        modifier(ErrorAlertModifier(title: title, message: message))
    }
}

private struct ErrorAlertModifier: ViewModifier {
    let title: String
    @Binding var message: String?

    func body(content: Content) -> some View {
        content.alert(
            title,
            isPresented: Binding(
                get: { message != nil },
                set: { if !$0 { message = nil } }
            )
        ) {
            Button("OK", role: .cancel) { message = nil }
        } message: {
            Text(message ?? "")
        }
    }
}
