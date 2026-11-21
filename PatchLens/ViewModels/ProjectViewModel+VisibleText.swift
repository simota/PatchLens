import CoreGraphics
import Foundation

/// 画面上の文字（`visibleText`）の編集と、画像からの読み取り（docs/spec/07）。
extension ProjectViewModel {
    /// Inspector の複数行入力（1 行 = 1 要素）から更新する。空なら削除。
    func updateVisibleText(editorText text: String, for id: Annotation.ID) {
        guard let index = project.annotations.firstIndex(where: { $0.id == id }) else { return }
        let lines = VisibleText.lines(fromEditorText: text)
        guard project.annotations[index].visibleText != lines else { return }
        project.annotations[index].visibleText = lines
    }

    /// 読み取りできる注釈か（画像と領域がそろっている）。メニュー・ボタンの活性制御に使う。
    func canReadVisibleText(for id: Annotation.ID) -> Bool {
        guard let annotation = project.annotations.first(where: { $0.id == id }) else { return false }
        return VisibleText.readingTarget(for: annotation, in: project) != nil
    }

    var canReadVisibleTextForSelection: Bool {
        !isReadingVisibleText && selectedAnnotationIDsInOrder.contains { canReadVisibleText(for: $0) }
    }

    var isReadingVisibleText: Bool { !readingVisibleTextIDs.isEmpty }

    /// 選択中の変更の画面上の文字を読み取る（Edit > Read Visible Text）。
    func readVisibleTextForSelection() {
        let ids = selectedAnnotationIDsInOrder
        Task { await readVisibleText(for: ids) }
    }

    /// 指定した注釈の領域から文字を読み取り、`visibleText` を置き換える。
    ///
    /// - 読むのはマスクを適用した画像で、マスクに重なった行はさらに捨てる（隠した情報を指示文へ出さない）。
    /// - 読み取りはメインスレッド外で行う。途中で別のプロジェクトを開いた場合や、領域を動かした場合は
    ///   結果を捨てる（古い位置の文字を書き込まない）。
    /// - 書き込みは 1 つの Undo ステップ。文字が見つからなかった注釈は変更しない。
    /// - Returns: 文字を書き込んだ注釈の数。
    @discardableResult
    func readVisibleText(for ids: [Annotation.ID]) async -> Int {
        let generation = documentGeneration
        let imageRevision = imageImportGeneration
        var jobs: [VisibleTextReadJob] = []
        var unreadable = 0
        for id in ids where !readingVisibleTextIDs.contains(id) {
            guard let annotation = project.annotations.first(where: { $0.id == id }),
                  let target = VisibleText.readingTarget(for: annotation, in: project) else { continue }
            let panelImage: CGImage?
            if let variant = target.asset.variant {
                panelImage = image(forVariantKey: variant.key)
            } else {
                panelImage = image(for: target.asset.role)
            }
            guard let panelImage else {
                unreadable += 1
                continue
            }
            jobs.append(VisibleTextReadJob(id: id, target: target, image: panelImage, masks: project.redactionsApplying(to: target.asset)))
        }
        guard !jobs.isEmpty else {
            visibleTextMessage = unreadable > 0
                ? "The image for this change could not be opened, so no text was read."
                : "Select a change with an area on an image to read its text."
            return 0
        }
        readingVisibleTextIDs.formUnion(jobs.map(\.id))
        visibleTextMessage = nil

        let readIDs = Set(jobs.map(\.id))
        let results: [VisibleTextReadResult] = await Task.detached(priority: .userInitiated) { [jobs] () -> [VisibleTextReadResult] in
            let applier = RedactionApplier()
            var output: [VisibleTextReadResult] = []
            for job in jobs {
                var result = VisibleTextReadResult(id: job.id, rect: job.target.rect, lines: nil, failed: false)
                do {
                    // マスク適用に失敗したら読まない（未マスクの画像から文字を拾わない）。
                    let masked = try applier.redacted(job.image, redactions: job.masks)
                    let recognized = try VisibleTextReader.recognize(in: masked, region: job.target.rect)
                    result.lines = VisibleText.lines(from: recognized, excluding: job.masks.map(\.rect))
                } catch {
                    result.failed = true
                }
                output.append(result)
            }
            return output
        }.value

        readingVisibleTextIDs.subtract(jobs.map(\.id))
        // 別のプロジェクトを開いた・画像を差し替えた場合は、古い画像から読んだ文字を書き込まない。
        guard generation == documentGeneration else { return 0 }
        guard imageRevision == imageImportGeneration else {
            visibleTextMessage = "The image changed while reading. Read the text again."
            return 0
        }

        commitUndoCheckpoint()
        var written = 0
        var empty = 0
        var failed = 0
        var moved = 0
        var remasked = 0
        for result in results {
            guard let index = project.annotations.firstIndex(where: { $0.id == result.id }) else { continue }
            // 読み取り中に領域を動かした注釈には、古い位置の文字を書き込まない。
            guard VisibleText.readingTarget(for: project.annotations[index], in: project)?.rect == result.rect else {
                moved += 1
                continue
            }
            // 読み取り中にマスクを追加・移動・付け替えた注釈には、古いマスクで読んだ文字を書き込まない
            // （新しく隠した範囲の文字を指示文へ出さない）。
            if let job = jobs.first(where: { $0.id == result.id }),
               project.redactionsApplying(to: job.target.asset) != job.masks {
                remasked += 1
                continue
            }
            if result.failed { failed += 1; continue }
            guard let lines = result.lines else { empty += 1; continue }
            project.annotations[index].visibleText = lines
            written += 1
        }
        commitUndoCheckpoint()

        // 読み取り中に別の変更を選んだ場合、その変更の下に古い結果の説明を出さない。
        guard !readIDs.isDisjoint(with: selectedAnnotationIDsInOrder) else { return written }
        var notes: [String] = []
        if empty > 0 { notes.append("No readable text was found in \(empty) change\(empty == 1 ? "" : "s").") }
        if failed > 0 { notes.append("Text could not be read for \(failed) change\(failed == 1 ? "" : "s").") }
        if moved > 0 { notes.append("\(moved) change\(moved == 1 ? " was" : "s were") moved while reading; read again.") }
        if remasked > 0 { notes.append("Masks changed while reading; read the text again.") }
        if unreadable > 0 { notes.append("\(unreadable) image\(unreadable == 1 ? "" : "s") could not be opened.") }
        visibleTextMessage = notes.isEmpty ? nil : notes.joined(separator: " ")
        return written
    }
}

/// 読み取り 1 件分の入力（main actor で集めて、読み取りはメインスレッド外で行う）。
struct VisibleTextReadJob {
    var id: Annotation.ID
    var target: VisibleText.ReadingTarget
    var image: CGImage
    var masks: [Redaction]
}

struct VisibleTextReadResult {
    var id: Annotation.ID
    var rect: RectValue
    var lines: [String]?
    var failed: Bool
}
