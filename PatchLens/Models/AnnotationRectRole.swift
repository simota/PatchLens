import Foundation

/// 注釈が参照する矩形の役割。`single` モードは `targetRect`、`beforeAfter` モードは
/// before/after パネルでそれぞれ `beforeRect` / `afterRect` を描画する（docs/spec/06）。
/// variants モードは `.variant(key:)` でパネルの variantKey を指定し `variantRects` から検索する（docs/spec/16）。
/// 描画色（`overrideColor`）は Canvas 側の extension に置き、モデル・サービスから UI に依存しない。
enum AnnotationRectRole: Equatable {
    case target
    case before
    case after
    /// variants モードのパネル識別子（variantKey）。
    case variant(key: String)
}
