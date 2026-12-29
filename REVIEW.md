# REVIEW.md

## Important とするもの
- 保存済み `.patchlens` が開けない、または内容が失われる変更
- マスクした領域が、いずれかの書き出しに残る変更
- Swift・Schema・`scripts/validate_export.py` の間で公開形式が食い違う変更
- `.github/CODEOWNERS` が挙げるパスの、目的と検証結果の説明がない変更

## 指摘しないもの
- `make verify` が検査する項目（検査名は `scripts/verify.py` の `CHECKS`）
- 生成物の書式: `samples/`、`site/first-contract/`、`PatchLensTests/Fixtures/VerifyGoldenFixtures/`

## 必ず確認するもの
- `AGENTS.md` の「規律」の各項目
- 指摘には `file:line` を付ける
