# 機能マップ

テスト欄はクラス名。1 クラスだけの実行:

```sh
xcodebuild test -project PatchLens.xcodeproj -scheme PatchLens -destination 'platform=macOS' -only-testing:PatchLensTests/<クラス名>
```

| 機能 | 入口 | 実装 | テスト |
|---|---|---|---|
| 画像の取り込み・貼り付け | `PatchLens/App/ClipboardImageCommands.swift` | `PatchLens/Services/ImageImportService.swift`、`PatchLens/ViewModels/ProjectViewModel+Paste.swift` | `ClipboardImageImportTests`、`OpenImagesFromFinderTests`、`ImageImportDeduplicationTests` |
| 注釈の作成・移動・サイズ変更 | `PatchLens/Views/CanvasEditorView.swift` | `PatchLens/ViewModels/ProjectViewModel+Annotations.swift`、`PatchLens/ViewModels/ProjectViewModel+Move.swift`、`PatchLens/Canvas/CoordinateMapper.swift` | `CanvasToolAnnotationTests`、`MoveAnnotationTests`、`ResizeAnnotationTests`、`CoordinateMapperTests` |
| 一括編集・複製・並び替え | `PatchLens/Views/BulkEditSectionView.swift` | `PatchLens/Services/AnnotationBatchEditor.swift` | `AnnotationBatchEditorTests`、`AnnotationBatchEditTests` |
| 変更のコピーと貼り付け | `PatchLens/App/ChangeClipboardCommands.swift` | `PatchLens/Services/AnnotationClipboard.swift` | `AnnotationClipboardTests` |
| 画面上の文字（Visible text） | `PatchLens/Views/InspectorView+Annotations.swift` | `PatchLens/Services/VisibleTextReader.swift`、`PatchLens/Models/VisibleText.swift` | `VisibleTextTests` |
| コード上の手がかり（Code hints） | `PatchLens/Views/InspectorView+Annotations.swift` | `PatchLens/Models/CodeHint.swift` | `CodeHintTests`、`CodeHintDiagnosticsTests` |
| 指示文の下書き | `PatchLens/Views/InspectorView+Annotations.swift` | `PatchLens/Services/InstructionDraft.swift` | `InstructionDraftTests`、`InstructionDraftViewModelTests` |
| マスク | `PatchLens/Views/InspectorView+Redactions.swift` | `PatchLens/Services/RedactionApplier.swift` | `RedactionApplierTests`、`PerImageRedactionTests`、`RedactionMoveTests` |
| 差分候補の検出・統合・分割 | `PatchLens/Views/InspectorView+DiffDetection.swift` | `PatchLens/Services/DiffEngine.swift`、`PatchLens/Services/DiffGroupEditor.swift` | `DiffEngineValidationTests`、`DiffGroupEditorTests`、`DiffMergeSplitTests` |
| Variants | `PatchLens/Views/AnnotatedCanvasView+VariantsMode.swift` | `PatchLens/ViewModels/ProjectViewModel+Variants.swift` | `VariantsViewModelTests`、`VariantConfirmTests`、`DeleteVariantTests` |
| 可読性の診断 | `PatchLens/Views/ReadabilityHUDView.swift` | `PatchLens/Services/ReadabilityDiagnostics.swift` | `ReadabilityDiagnosticsTests`、`LiveDiagnosticsTests` |
| 書き出し | `PatchLens/Views/ExportPreviewView.swift` | `PatchLens/Services/ExportRenderer.swift`、`PatchLens/Services/SheetRenderer.swift`、`PatchLens/Services/MarkdownRenderer.swift`、`PatchLens/Services/JSONRenderer.swift` | `ExportFolderTests`、`SheetRendererTests`、`MarkdownRendererTests`、`JSONRendererTests` |
| 手渡しとチャット用の依頼文 | `PatchLens/Views/ExportHandoffView.swift` | `PatchLens/Services/ExportHandoff.swift`、`PatchLens/Services/AgentChatPrompt.swift` | `ExportHandoffTests`、`AgentChatPromptTests` |
| 保存・読み込み | `PatchLens/App/PatchLensFileCommands.swift` | `PatchLens/Persistence/ProjectStore.swift`、`PatchLens/ViewModels/ProjectViewModel+ProjectIO.swift` | `ProjectStoreFailureTests`、`ProjectStorePackagingTests`、`OpenSaveReopenTests` |
| 自動退避と復元 | `PatchLens/App/PatchLensApp.swift` | `PatchLens/Persistence/RecoveryStore.swift`、`PatchLens/ViewModels/ProjectViewModel+Recovery.swift` | `RecoveryStoreTests`、`CrashRecoveryTests` |
| 実装結果の採点（Verify） | `PatchLens/Views/VerifyPanelView.swift` | `PatchLens/Services/ConformancePassRunner.swift`、`PatchLens/Services/ConformanceEngine.swift`、`PatchLens/Services/AlignmentEstimator.swift` | `ConformanceEngineTests`、`ConformanceGuardrailTests`、`VerifyGoldenFixtureTests` |
| エージェント報告の照合 | `PatchLens/Views/AgentReportView.swift` | `PatchLens/Services/AgentReportCheck.swift` | `AgentReportCheckTests`、`AgentReportViewModelTests` |

Xcode のテストクラス以外で検証する機能:

| 機能 | 入口 | 実装 | 実行 |
|---|---|---|---|
| `patchlens` CLI | `PatchLensVerifyCLI/main.swift` | `PatchLens/Services/HeadlessVerifyRunner.swift`、`PatchLens/Services/ContractPrintCLI.swift` | `make cli-test` |
| 書き出しフォルダの検証 | `scripts/validate_export.py` | `scripts/instruction_validation.py`、`scripts/inventory_validation.py`、`scripts/png_validation.py` | `make export-validation-test` |
| オフラインレビュー | `scripts/review_export.py` | `scripts/review_assets/` | `make review-test` |
| 主要導線の UI テスト | `PatchLensUITests/PatchLensUITests.swift` | `PatchLens/Utilities/UITestSupport.swift` | `make test` |
