# PatchLens

PatchLens は、UI のスクリーンショットに修正指示と「変更しない箇所」を構造化して記録し、コーディングエージェントへ渡すための macOS アプリです。注釈データから `annotated.png`、`instructions.md`、`annotations.json` を生成し、画像だけでは曖昧になりやすい実装意図を共有できます。

## 開発状況

現在はソースから実行できる **Local MVP** です。一般配布向けの Developer ID 署名、notarization、公開リリースはまだ完了していません。リポジトリの公開は、ダウンロード可能なアプリの提供や特定の成果を保証するものではありません。

## 主な機能

- 単一画像、before/after、複数 variant のプロジェクト（variant ごとの領域も Inspector で px 単位に指定可能）
- クリップボードのスクリーンショットや、コピーした画像ファイルの貼り付け（Edit > Paste Image, ⇧⌘V / File > New Project from Clipboard、[仕様](docs/spec/22_clipboard_images.md)）
- 領域、矢印、テキスト、制約（Do Not Change）を含む構造化注釈
- 変更ごとの「画面上の文字」（Visible text）。エージェントがコード検索で対象の要素を見つける手がかりとして `instructions.md` / `annotations.json` へ出力。手入力のほか、端末内で画像から読み取れる（Read from Image / Edit > Read Visible Text ⌃⌘T、マスクした部分は読まない）
- 変更ごと・画面全体の「コード上の手がかり」（Code hints: `file:` / `component:` / `selector:` / `route:`）。依頼者が知っている所在を名指しし、同じ見た目の別コンポーネントをエージェントが直す危険を減らす。`instructions.md` / `annotations.json` / オフラインレビューへ出力
- 変更のコピーと貼り付け（Edit > Copy Changes ⌥⌘C / Paste Changes ⌥⌘V）。別のプロジェクトや解像度の違う撮影へ、指示と保護範囲を画像寸法に合わせて持ち込む（縦横比が違う等で位置が近似になった変更は Needs work）
- 構造化項目からの指示文の下書き。Do Not Change・文言の before/after・数値デルタ・移動先・振る舞いを英語の命令文へ言い換え、Inspector の **Use Draft** で 1 件、Edit > **Draft Missing Instructions**（⌃⌘I）で空の指示文をまとめて埋める（一括では状態を変えず、確認を残す）
- 書き出し画像だけに適用する個人情報マスク。before/after・variants では画像ごとに別の位置へ置ける（原本は変更しない）
- 差分候補の検出と確認フロー（候補の統合・領域内の再検出による分割）
- Changes 一覧の検索と状態別の絞り込み（Edit > Find in Changes, ⇧⌘F）
- 複数選択した変更の一括編集（状態・意図・優先度・種類）、複製（⌘D）、並び替え（出力の読み順 `A1..An` を決める）
- 注釈付き PNG、Markdown 指示、JSON データの書き出し（File > Export… ⇧⌘E。前回の出力先を記憶し、File > Export Again ⌥⌘E でパネルなしに同じ場所へ再出力。書き出し後のシートから依頼文と `annotated.png` をそれぞれクリップボードへコピー可能）
- ファイルを開けないチャット欄向けの依頼文（手渡しシートの **Copy Chat Prompt**、CLI の `patchlens instructions --format prompt`）。`instructions.md` の本文を埋め込み、画像は Copy Image で添付する
- `.patchlens` パッケージによるローカル保存と、未保存作業の自動退避・異常終了後の復元（[仕様](docs/spec/21_crash_recovery.md)）
- エージェントの返答の照合（Actions › Check Agent Report…）。`instructions.md` が求める「ID ごとの報告」を貼ると、報告の抜け・変えなかった変更・保護範囲を変えたという記述・存在しない ID・Conformance Pass の判定との食い違いを一覧し、エージェントへ返す確認文をコピーできる（全モード対応、[仕様](docs/spec/23_agent_report_check.md)）
- GUI と同じ検証ロジックを利用するヘッドレス CLI: スクリーンショットを採点する `patchlens verify`、返答を照合する `patchlens report`、`.patchlens` から契約の本文を出す `patchlens instructions`
- Mac 以外でも書き出しフォルダの欠損・参照不一致を確認できる `validate_export.py`（一括検査・任意のPNG完全性検査・構造化指示の不足検査・未記載ファイルの検査に対応）
- 書き出しから単独HTMLを生成するオフラインレビュー（検索・絞り込み・対象確認、レビューJSONでの再開、複数レビューの競合を確認して統合、指摘Markdownの返却）

## 必要な環境

- macOS 14 以降
- Swift 6 コンパイラを含む Xcode（プロジェクトは Swift 5 言語モードでビルド）
- [XcodeGen](https://github.com/yonaskolb/XcodeGen) の `xcodegen` コマンド
- `make`

## セットアップ

```sh
git clone https://github.com/simota/PatchLens.git
cd PatchLens
make project
make build
make test
```

`PatchLens.xcodeproj` は `project.yml` から生成されるため、Git では管理しません。ソースの追加・移動後は `make project` を実行してください。

## よく使うコマンド

| コマンド | 用途 |
|---|---|
| `make project` | `project.yml` から Xcode プロジェクトを生成 |
| `make build` | Debug 構成でアプリをビルド |
| `make test` | ユニットテストと UI テストを実行 |
| `make run` | ビルドしたアプリを起動 |
| `make samples` | 合成画像を使った `.patchlens` サンプルを再生成 |
| `make cli` | ヘッドレス検証 CLI をビルド |
| `make cli-test` | 実 CLI の終了コード・標準出力・標準エラーを5つの golden シナリオと不正入力で検証 |
| `make cli-driver-test` | CLI 検証スクリプトの回帰テストを実行（Python 3、Xcode 不要） |
| `make export-validation-test` | 書き出し束の検証 CLI の回帰テストを実行（Python 3、Xcode 不要） |
| `make review-test` | オフラインレビューの生成・記録・指摘出力を検証（Python 3.9+、Node.js 18+、Xcode 不要） |
| `make architecture-check` | レイヤーの依存方向（View → ViewModel → Service、CLI 共有ソース）を静的に検査（Python 3、Xcode 不要） |
| `make portable-swift-test` | Xcode なしで、Foundation だけで動く Swift のモデル・出力・保存のテストを実行（Swift toolchain が必要、`SWIFT_BIN` で指定可。`make test` の代替ではない） |
| `make release-check` | ローカル archive の構造・署名・Hardened Runtime を検証 |

Release ビルドや一般配布準備に関するコマンドは [docs/release.md](docs/release.md) を参照してください。

## CLI

```sh
make cli
build/Build/Products/Debug/patchlens verify \
  --project /path/to/project.patchlens \
  --screenshot /path/to/after.png
```

検証結果は JSON として標準出力へ出力されます。判定に応じた終了コードを返すため、ローカルスクリプトや CI から利用できます。

エージェントの返答（`instructions.md` の「Report back by ID」への報告）を契約と照合するときは `report` を使います。
返答はファイルまたは標準入力（`-`）から読み、既定は人が読むテキスト、`--format json` で
[Schema](docs/schemas/agent_report_check.schema.json) に沿った JSON を出します。終了コードは `0` が注意点なし、
`1` が報告の抜け・食い違い・契約外の ID あり、`3` が入力の誤りです。報告の真偽や実装の合否は判定しません。

```sh
pbpaste | build/Build/Products/Debug/patchlens report \
  --project /path/to/project.patchlens --report -
```

アプリを開かずに契約の本文を読む・CI で差分を見るときは `instructions` を使います。Export と同じ規則で
`instructions.md`（`--format json` で `annotations.json`）の本文を標準出力へ書きます。画像やマスクは扱いません。

```sh
build/Build/Products/Debug/patchlens instructions --project /path/to/project.patchlens
# ファイルを開けないチャット欄へ貼る依頼文（instructions.md を埋め込む）
build/Build/Products/Debug/patchlens instructions --project /path/to/project.patchlens --format prompt | pbcopy
```

照合の規則と制限は [エージェント報告の照合仕様](docs/spec/23_agent_report_check.md) を参照してください。

`make cli-test` は CLI 本体をビルドし、合成プロジェクトでプロセスとしての契約を検証します。
コミット済みの golden JSON は更新しません。意図的に期待値を再生成する場合は `make verify-fixtures` を使います。

## 共有する画像の同梱設定

Inspector の **Output → Include source images** で、`source-images/` に別のスクリーンショットPNGを
同梱するか選べます。既定は従来どおりONです。設定はプロジェクトに保存され、Undo / Redoの対象になります。
ONのコピーには、設定されているマスクを適用します。原本の画像ファイルは変更しません。

OFFにしても、`annotated.png` や有効にした人間向け画像にはスクリーンショットが含まれます。
画像を匿名化する設定ではないため、共有前に実際の出力とマスクを確認してください。

## 書き出しフォルダを共有前・受領時に確認する

書き出したフォルダをコピー・共有した後、実装に使う前に欠損やデータの食い違いを確認できます。
macOS / Linux の Python 3.9 以降で、標準ライブラリだけを使います。macOS アプリのビルドや起動は必要ありません。

```sh
python3 scripts/validate_export.py "/path/to/PatchLens-export"
python3 scripts/validate_export.py "/path/to/PatchLens-export" --json
```

PNGの転送破損も調べる場合は `--check-images`、警告をCIの失敗条件にする場合は `--strict` を付けます。
複数フォルダを指定すると、各フォルダの結果と全体の判定を一度に取得できます。

```sh
python3 scripts/validate_export.py "/path/to/export-one" "/path/to/export-two" --check-images --strict --json
```

実装に使う前に、空の指示文、対象領域の欠落、singleモードの移動先、文言変更や動作説明の不足も
確認する場合は `--check-instructions` を付けます。警告を受け入れ失敗にするには `--strict` を併用します。

```sh
python3 scripts/validate_export.py "/path/to/PatchLens-export" --check-instructions --strict --json
# 同梱の合成データによる実エクスポートを、画像と構造化指示の両方から検査する
python3 scripts/validate_export.py artifacts/promo/assets/export --check-images --check-instructions --strict
```

JSONの `instructionChecks.completed` は追加検査を実行できたか、`passed` はその検査で指摘がなかったかを表します。
通常の注釈の不足は警告、画像間対応の空の指示文はエラーです。既存の整合性検査でエラーがある場合は
指示検査を実行せず、未実行と明示します。この機能は文章の意味・Markdownとの一致・画面の見た目を判定せず、
アプリのVisual Preflight全体を置き換えるものではありません。

共有前に、コピーや追記で混入した未記載の画像・隠しファイル・古い成果物を確認する場合は
`--check-inventory` を指定します。`manifest.json` にないファイルやディレクトリを警告し、
`--strict` を併用すると受け入れ失敗になります。入口の `README.md` は既存契約上の例外として許容します。

```sh
python3 scripts/validate_export.py "/path/to/PatchLens-export" --check-inventory --strict --json
# 画像・指示・ファイル構成をまとめて検査する
python3 scripts/validate_export.py artifacts/promo/assets/export --check-images --check-instructions --check-inventory --strict
```

未記載のディレクトリ内やリンク先は読み込みません。宣言された `source-images/` などは
ディレクトリ単位で含まれるため、その中の個々の画像が必要か、機密情報を含むかまでは判定できません。
`inventoryChecks.completed` は定義した範囲を列挙できたか、`passed` はその検査に指摘がなかったかを示します。
自動削除は行いません。報告された内容を確認して整理し、同じコマンドで再検査してください。
JSONをファイルへ保存する場合は、検査対象のフォルダの外へ出力してください。

`manifest.json` に記載されたファイルの存在、`annotations.json` とのモード・寸法・注釈 ID・座標の一致、
注釈間や版間の参照を読み取り専用で検査します。終了コードは `0` が検査範囲内で整合、`1` が不整合・
読み込み失敗（`--strict` では警告も含む）、`2` が引数の誤り、`130` が中断です。
入力ファイルの修正や外部への送信は行いません。従来の1フォルダ指定は同じレポート形式・既定判定を保ちます。

`--check-images` はPNGの構造・CRC・圧縮データ・走査行を上限付きで検査します。画像の見た目、
修正指示の正しさ、個人情報のマスク完了を保証しません。APNGはこの追加検査では未対応として報告します。
実装後のスクリーンショットを採点するときは、上の `patchlens verify` を使用します。
検証対象・互換性・制限は [書き出し束の検証仕様](docs/spec/19_export_bundle_validation.md) を参照してください。

人間向けの出力を有効にすると、`human_summary.md` から全体のデザイン方針と画像間の対応も確認できます。
複数 variant の変更禁止項目には、対象版と版ごとの座標を表示します。

## 受け取った指示をオフラインでレビューする

書き出しを受け取った人は、注釈・画像間の対応・全体方針を検索し、対象画像と照合して、
項目ごとに確認状態と指摘を記録できます。Macアプリを起動せず、既存のexportからHTMLを生成します。
生成処理はmacOS/LinuxのPython 3.9以降と標準ライブラリで動作します。

```sh
python3 scripts/review_export.py "/path/to/PatchLens-export" --output "/path/to/review.html"
# 機械可読の結果を取得する
python3 scripts/review_export.py "/path/to/PatchLens-export" --output "/path/to/another-review.html" --json
```

出力先は元のexportフォルダの外に、新しい `.html` ファイルとして指定してください。
生成したHTMLには必要な画像・データ・コードを埋め込むため、別の場所へ移しても通信なしで利用できます。
画像・指示のコピーを含むので、共有範囲は元の書き出しと同じように確認してください。

HTMLを開き、項目を検索・絞り込み、「未確認」「確認済み」「要対応」「質問」とメモを記録します。
**レビューJSONを保存**しておけば、同じ書き出しの画面へ読み込んで再開できます。
「要対応」「質問」にメモを付けて **指摘をMarkdownに** を選ぶと、未解決の指摘を元のID付きで返せます。
フィルタで非表示の指摘も対象にし、元の変更禁止条件・全体方針・修正指示の原文を保持します。
自動Verifyの合否ではなく、人間の確認記録です。元のプロジェクトを自動変更しません。

### 複数人・複数コピーのレビューをまとめる

同じ書き出しへのレビューJSONを受け取ったら、**別のレビューと統合**で一度に最大8ファイルを選べます。
現在のメモを保持してプレビューし、重複する記録は1件にまとめます。異なる状態やメモは、
項目ごとに採用する記録を選ぶか、**内容をまとめて編集する → すべてのメモを入れる**で両方を残せます。
すべての競合を確認して **統合を適用**すると、統合結果を既存のJSON保存・指摘Markdownへ渡せます。
取り消しや入力エラーでは現在のレビューを変更しません。読込ファイルは1件4 MiB、合計16 MiBまでです。

「JSONを読み込む」は1件の記録から再開する全置換、「別のレビューと統合」は現在の記録へ取り込む操作です。
同じ `A1` でも別の書き出しでは対象が変わり得るため、書き出しの識別子が異なるJSONは統合しません。

### 日本語の版名でも元画像を確認する

新しい書き出しの `manifest.json` は、パネルと実際に同梱したPNGの対応を `sourceImages` に記録します。
日本語・空白を含むキーや、ファイル名の正規化後に衝突する版でも、対応が明示された画像を選べます。
Before/Afterは画像ごとの実寸を使います。元画像を同梱しない設定では追加画像を読みません。

元画像がない場合や版キーと画像の対応が確定しない場合も、全体図と座標・指示を確認できます。
その場合は誤った画像へ矩形を重ねず、理由を表示します。
仕様・保存形式・上限・ブラウザでの受入確認は [オフラインレビュー仕様](docs/spec/20_offline_review.md) を参照してください。
実行した検証と未検証項目は [機能評価](docs/audits/2026-11-05-offline-review.md) に記録しています。

## サンプルとドキュメント

- [samples/README.md](samples/README.md): 合成画像だけを使った確認用プロジェクト
- [docs/README.md](docs/README.md): プロダクト仕様、データモデル、アーキテクチャの索引
- [docs/schemas](docs/schemas): 注釈、プロジェクト、書き出し設定の JSON Schema
- [docs/templates](docs/templates): エージェント向け Markdown テンプレート

## プライバシーとセキュリティ

現行実装は、ユーザーが選択した画像とプロジェクトを Mac 上で処理します。テレメトリや解析機能、アカウント機能、外部サービスへの自動アップロードは実装していません。詳しくは [PRIVACY.md](PRIVACY.md) を参照してください。

脆弱性を発見した場合は公開 Issue ではなく、[SECURITY.md](SECURITY.md) に記載した非公開の報告方法を利用してください。

## コントリビューション

Issue と小さく焦点を絞った Pull Request を歓迎します。開発手順と確認事項は [CONTRIBUTING.md](CONTRIBUTING.md) を参照してください。

## ライセンス

[MIT License](LICENSE) で提供します。
