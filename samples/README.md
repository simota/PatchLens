# サンプル `.patchlens` パッケージ

アプリで繰り返し開いて全注釈内容を目視確認するための、自己完結な `.patchlens` パッケージ集です。
すべて**手書き JSON ではなく**、アプリの実 `Codable` / `ProjectStore` を通して生成しているため、型・必須
フィールド・自己完結性（`images/` 同梱・`project.json` の相対パス化）が保証されています。

各パッケージは `project.json`（プロジェクト定義）と `images/`（合成 PNG）を含み、ソースを削除しても
そのまま可搬・再オープンできます。

## 開き方

アプリを起動し、**File > Open** から該当の `.patchlens` ディレクトリを選択します。

## パッケージ一覧

### `AllAnnotations-Single.patchlens`（mode: `single`）

ログイン画面の改善指示。`AnnotationType` の**全 12 case を最低 1 件ずつ**網羅します。

| 確認できること | 内容 |
|---|---|
| AnnotationType 全 case | layout / spacing / copy / style / move / resize / add / remove / replace / constraint / behavior / note（計 14 注釈） |
| priority 分散 | high / medium / low をそれぞれ複数 |
| status 分散 | `confirmed` を基本に、`candidate`（A8）・`ignored`（A9）を各 1 件（出力対象外挙動の確認用） |
| constraint / doNotChange | A11（`brandLock`）・A12（`legalLock`）に `constraintReason` 付き |
| before / after | 多くの注釈に変更前後テキストを記載 |
| instruction の言語混在 | 単一 `instruction` に日本語・英語を混在（A3 / A6 / A9 / A12 / A14 などは英語のまま）。人間用は日本語ラベル付き表示、LLM 用は英語構造で出力されることの確認用 |
| move（2 系統） | A5 = `destinationRect` + `moveDelta`、A6 = `destinationAnchor` のみ |
| numericDelta | A2（margin-top 8→24px）/ A4（border-radius 0→12px）/ A7（width 360→480px） |
| behaviorSpec | A13（trigger=submit / condition / action） |
| shape 分散 | rect / arrow / text を散在 |
| tags | 多くの注釈に付与 |
| ZoomInset | Z1（ボタン余白）/ Z2（角丸）の 2 件 |
| Relation | R1（matchSize + value）/ R2（align + axis） |
| ProjectDirective | D1（modernize / stripeClean / tokenIntents / excludes / acceptanceCriteria） |
| Redaction | M1（blur） |
| メタデータ | title / goal（日本語）/ screenName / preparedBy |

### `BeforeAfter.patchlens`（mode: `beforeAfter`）

ダッシュボードの before / after レビュー。before・after 2 枚の画像を持ちます。

| 確認できること | 内容 |
|---|---|
| before/after 画像 | `dashboard-before@2x.png` / `dashboard-after@2x.png` |
| beforeRect / afterRect | A1（両方）/ A2（after のみ=add）/ A3（before のみ=remove）/ A4（両方=constraint） |
| constraint | A4（`layoutLock`、左ナビ固定） |
| DiffGroup（複数・分類分散） | G1=`changed` / G2=`added` / G3=`removed` / G4=`unknown`（status は confirmed / candidate を混在） |
| ZoomInset | Z1（ヘッダー配色の before/after 拡大） |
| メタデータ | goal（日本語）あり |

### `Variants.patchlens`（mode: `variants`）

設定画面の Web / App パリティ。プラットフォーム軸の variant 2 枚を持ちます。

| 確認できること | 内容 |
|---|---|
| variant 付き画像 | `settings-web@2x.png`（Web）/ `settings-app@3x.png`（App） |
| variantRects | A1 / A2 / A3 が web・app 両版の rect を単一 ID で保持 |
| variantInstructions | A1 が App 版のみ指示文を上書き |
| constraint | A3（`accessibility`、プラットフォーム固有ナビ固定） |
| Correspondence（複数・parity 分散） | C1=`shouldMatch` / C2=`missing` / C3=`mismatch` / C4=`extra` |
| Redaction | M1（blur） |
| メタデータ | goal（日本語）あり |

### `FirstContract.patchlens`（mode: `single`）

初回体験用の最小の実装契約。アプリに同梱され、single モードの空キャンバスの「Open the sample contract」と
File > Open Sample Contract から開けます（保存先を持たない新規ドキュメントとして開き、同梱物へは書き戻しません）。

| 確認できること | 内容 |
|---|---|
| 変更 2 件 | A1 spacing（主ボタン上の余白 8px → 32px、numericDelta 付き）/ A2 copy（メール欄のプレースホルダ） |
| Do Not Change 1 件 | A3（`brandLock`、ロゴ） |
| ZoomInset | Z1（A1）/ Z2（A2） |
| 書き出しゲート | 警告なしでそのまま書き出せる（生成テストで assert） |

同じ生成で実エクスポートも作り、`annotated.png`・`instructions.md`・`annotations.json` を
`site/first-contract/` へ置きます。サイトの「3つは、別々の資料ではない。」節はこの実出力を載せています。

### `FirstContract-BeforeAfter.patchlens`（mode: `beforeAfter`）/ `FirstContract-Variants.patchlens`（mode: `variants`）

同じ考え方の before/after 版と variants 版。アプリに同梱され、それぞれのモードの空キャンバスにある
「Open the before/after sample」「Open the variants sample」から開けます。

| パッケージ | 変更 | Do Not Change |
|---|---|---|
| `FirstContract-BeforeAfter` | A1 style（ヘッダーのアクセント、Z1 付き）/ A2 add（クイックアクションカード、after のみ） | A3（`layoutLock`、サイドバー） |
| `FirstContract-Variants` | A1 spacing（Web と App の主ボタン上の余白）/ C1 shouldMatch（ボタン文言） | A2（`brandLock`、両版のロゴ） |

どちらも警告なしでそのまま書き出せることを生成テストで assert しています。

## 再生成方法

```sh
make samples
```

`make samples` は `SampleProjectGeneratorTests` のみを実行してパッケージを生成し、`samples/` へコピーします。

仕組み: App Sandbox（`files.user-selected.read-write` のみ許可）下では、テストホストはリポジトリの
`samples/` へ直接書き込めません。そのため

1. テストはアプリのサンドボックスコンテナ内 Caches
   （`~/Library/Containers/com.patchlens.PatchLens/Data/Library/Caches/patchlens-samples/`）へ生成し、
2. サンドボックス外で動く `make` がそこから `samples/` へコピーする

という二段構成にしています。生成テストは環境変数 `PATCHLENS_SAMPLE_OUT` が設定されているときのみ実行され、
未設定の通常 `make test` では skip されます（生成物でツリーを汚しません）。

各生成は保存後に `ProjectStore().load()` でラウンドトリップし、注釈数・各 AnnotationType の網羅・status /
priority の分散・自己完結性（画像同梱・相対パス）をテスト内 assert で検証しています。
