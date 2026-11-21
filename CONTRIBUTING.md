# PatchLens へのコントリビューション

Issue や Pull Request を歓迎します。Local MVP の品質を保つため、変更は小さく、目的を一つに絞ってください。

## Issue を作る前に

1. 既存の Issue と Pull Request に同じ報告や提案がないか確認します。
2. バグの場合は、再現手順、期待する結果、実際の結果、macOS / Xcode のバージョンを整理します。
3. 大きな機能追加や仕様変更は、実装を始める前に Issue で方向性を相談します。

未修正の脆弱性は Issue に投稿せず、[SECURITY.md](SECURITY.md) の非公開報告手順を利用してください。実在するユーザーのスクリーンショット、認証情報、個人情報を添付しないでください。

## 開発環境

- macOS 14 以降
- Swift 6 コンパイラを含む Xcode
- XcodeGen
- `make`

```sh
make project
make build
make test
make cli-test
```

`make cli-test` は独立した CLI ターゲットもビルドし、終了コード・stdout・stderr・JSON を
コミット済み golden と照合します。`make cli-driver-test`、`make export-validation-test`、`make architecture-check`、`make distribution-signing-test` は
Xcode がない環境でも実行できますが、macOS のビルド・XCTest を代替するものではありません。

`make export-validation-test` はコミット済みの実エクスポートと合成の正常・異常フォルダを使い、
`scripts/validate_export.py` の入力不変性、参照整合、パス境界、プロセス終了コードを検査します。
既存エクスポートや golden を再生成・上書きしません。

`PatchLens.xcodeproj` は `project.yml` から生成されるためコミットしません。Swift ファイルを追加・移動した場合は `make project` で再生成してください。

## 変更時の原則

- 既存の SwiftUI、Swift、JSON の命名規則と構造に合わせます。
- 注釈データを single source of truth とし、画像・Markdown・JSON の出力を同期させます。
- 画像座標と View 座標の変換を `CoordinateMapper` に集約します。
- 公開入力やファイル読み込みの境界では、不正値と失敗を明示的に扱います。
- 仕様や公開インターフェースを変える場合は、関連する `docs/`、Schema、サンプルも更新します。
- 新しい依存関係は必要性と保守性を説明できる場合に限定します。

## Pull Request

Pull Request には次を含めてください。

- 変更の目的と範囲
- 関連する Issue
- 実行した検証（例: `make test`）
- UI 変更時のスクリーンショットまたは生成結果（機密情報を含まないもの）
- 既知の制約、未検証箇所、互換性への影響

無関係なリファクタリングを混ぜず、レビュー可能な大きさに分けてください。コミットメッセージは変更内容を簡潔な命令形で表現してください。
