import Foundation

/// UserDefaults 連動の機能フラグ。テスト容易性のため `UserDefaults` を注入できる。
struct FeatureFlags {
    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    /// Conformance Pass（編集後検証ループ）のゲートフラグ。
    /// ロールアウト完了により既定 ON。`object(forKey:)` が nil（未設定）のときのみ true とし、
    /// 明示的に false がセットされていれば kill-switch として無効化を維持する
    /// （`defaults.bool(forKey:)` は未設定キーも false を返すため区別できず使えない）。
    var conformancePass: Bool {
        guard let stored = defaults.object(forKey: Key.conformancePass) else { return true }
        return (stored as? Bool) ?? true
    }

    /// `UserDefaults` のキー名。テスト・設定 UI から参照する。
    enum Key {
        static let conformancePass = "featureFlag.conformancePass"
    }
}
