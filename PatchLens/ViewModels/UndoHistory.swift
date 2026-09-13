import Foundation

/// 値型ステートのスナップショット式 Undo/Redo 履歴（docs/spec/10 のドキュメント編集を対象）。
///
/// 設計方針:
/// - `commit(_:)` は「変更が落ち着いた状態」を取り込む。`baseline` と異なれば、変更前の `baseline` を
///   undo スタックへ積む。呼び出し側がドラッグ確定など 1 ジェスチャの終端で 1 回呼ぶことで、
///   「1 ジェスチャ = 1 Undo ステップ」の粒度になる（中間フレームは coalesce される）。
/// - `beginSuppress()` / `endSuppress(folding:)` は Undo 対象外の操作（画像取り込み等）を履歴に残さない。
///   サプレス中の `commit` はエントリを積まず baseline に折り込むだけ。
/// - `reset(to:)` は開く / 新規でドキュメントを差し替えたときに履歴を破棄する（ファイル境界）。
///
/// 純粋なロジックのみで Combine / タイマーを持たないため、単体テストで決定的に検証できる。
final class UndoHistory<State: Equatable> {
    /// 直近に確定した状態。`commit` の比較基準であり、undo/redo で更新される。
    private(set) var baseline: State
    private var undoStack: [State] = []
    private var redoStack: [State] = []
    /// Undo 対象外操作のネスト深さ。> 0 の間は commit がエントリを積まない。
    private var suppressDepth = 0
    private let limit: Int

    init(initial: State, limit: Int = 50) {
        self.baseline = initial
        self.limit = limit
    }

    var canUndo: Bool { !undoStack.isEmpty }
    var canRedo: Bool { !redoStack.isEmpty }
    /// 保存時の画像保持など、現在の履歴全体が参照するリソースを列挙するためのスナップショット。
    var states: [State] { [baseline] + undoStack + redoStack }

    /// 落ち着いた状態を取り込む。baseline と異なれば変更前 baseline を undo へ積み redo を捨てる。
    /// - Returns: 履歴が変化した（エントリを積んだ）か。
    @discardableResult
    func commit(_ current: State) -> Bool {
        // サプレス中（画像取り込み等）はエントリを積まず baseline に折り込むだけ。
        if suppressDepth > 0 {
            baseline = current
            return false
        }
        guard current != baseline else { return false }
        undoStack.append(baseline)
        if undoStack.count > limit {
            undoStack.removeFirst()
        }
        redoStack.removeAll()
        baseline = current
        return true
    }

    /// 直前状態を返し、現在状態を redo へ積む。返り値を呼び出し側がステートへ適用する。
    func undo(current: State) -> State? {
        guard let previous = undoStack.popLast() else { return nil }
        redoStack.append(current)
        baseline = previous
        return previous
    }

    /// やり直し: 次状態を返し、現在状態を undo へ積む。
    func redo(current: State) -> State? {
        guard let next = redoStack.popLast() else { return nil }
        undoStack.append(current)
        baseline = next
        return next
    }

    /// 履歴を破棄して baseline を差し替える（ドキュメントを開く / 新規作成のファイル境界）。
    func reset(to state: State) {
        undoStack.removeAll()
        redoStack.removeAll()
        suppressDepth = 0
        baseline = state
    }

    /// baseline と undo/redo スタックの全エントリへ `transform` を適用する。
    /// 保存時のパス付け替えのように「履歴上のどの時点でも成り立つべき正規化」を、
    /// 既に積まれたエントリへも波及させるために使う。付け替えないと、保存前に積まれた
    /// エントリが旧ソースパスを保持し続け、undo で復元 → 再保存時にソース欠落として
    /// パッケージ内の唯一のコピーが prune で失われる。
    func remapAll(_ transform: (State) -> State) {
        baseline = transform(baseline)
        undoStack = undoStack.map(transform)
        redoStack = redoStack.map(transform)
    }

    /// Undo 対象外操作の開始（ネスト可）。
    func beginSuppress() {
        suppressDepth += 1
    }

    /// Undo 対象外操作の終了。最外で baseline を現在状態へ同期し、操作全体を履歴に残さない。
    func endSuppress(folding current: State) {
        suppressDepth = max(0, suppressDepth - 1)
        if suppressDepth == 0 {
            baseline = current
        }
    }
}
