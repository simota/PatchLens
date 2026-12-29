# AGENTS.md

## 構成
- 依存は `PatchLens/Views/`・`PatchLens/Canvas/` → `PatchLens/ViewModels/` → `PatchLens/Services/`・`PatchLens/Persistence/` → `PatchLens/Models/` の一方向。規則の定義と検査は `scripts/check_architecture.py`（`make architecture-check`）
- 機能の実装とテストの場所は `docs/feature-map.md`
- `PatchLens.xcodeproj` は `project.yml` から生成する。Swift ファイルを追加・移動したら `make project`

## コーディング
- 新しい振る舞いにはテストを付ける
- 公開形式を変えるときは `docs/schemas/`・`docs/examples/`・Swift・`scripts/validate_export.py` をそろえる（`make schema-check`）
- `samples/` と `site/first-contract/` は `make samples`、`PatchLensTests/Fixtures/VerifyGoldenFixtures/` は `make verify-fixtures` で再生成し、手で編集しない
- 親ビューに `accessibilityIdentifier` を付けるときは、先に `.accessibilityElement(children: .contain)` を付ける

## 検証
- 変更のたびに `make verify`、Pull Request の前に `make verify ARGS=--all`。結果が今のツリーのものかは `make verify-status`
- 終了コード 1 は失敗、2 は未実行の検査あり。未実行は未検証として報告する
- ログは `build/verify/logs/`、結果は `build/verify/result.json`
- `make test` の UI テストは実際のマウスとキーボードを使う。システム設定 > キーボード > キーボードナビゲーションをオンにしておく
- `make test` と `make cli-test` は同じアプリコンテナを使うため、同時に実行しない

## 安全
- 秘密情報や個人のローカルパスを出力・コミットしない（`make hygiene-check`）
- 次は変更前に人の承認を得る: 公開 Schema、依存関係、entitlements、署名と配布、`.github/CODEOWNERS` が挙げるパス

## Pull Request
- テンプレートの全項目を埋め、`make verify` の出力を貼る
- 必須チェックが失敗している Pull Request はマージしない

## 規律（コマンドでは検査されない）
- 既存のテストを、人の同意なしに削除・skip しない
- 警告や型エラーは直し、抑制しない
- 新しいコードのコメントは、外部制約の出典、ツールの指示、ライセンス、テストの判定基準の識別子だけにする
- コードと文書に `TODO`・`FIXME` や「とりあえず」のような保留の言葉を残さない。未完了は報告に書く
- 振る舞いや設計を説明する文書を増やさない。理由はコミットメッセージに書く
- 変更は依頼の範囲に限り、無関係な修正は別の Pull Request にする
