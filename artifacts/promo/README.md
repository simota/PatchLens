# PatchLens プロモーション動画

`final-promo.mp4` — 40 秒 / 1920×1080 / 30fps / H.264 (yuv420p, BT.709, CRF 30) + AAC 96 kbps 48 kHz stereo / 約 2.0 MB / −13.9 LUFS・ピーク −1.2 dBFS。

コンセプトと構成は [`storyboard.md`](storyboard.md)、改善サイクルの記録は [`pdca-report.md`](pdca-report.md) を参照してください。

## ディレクトリ

| パス | 内容 |
|---|---|
| `final-promo.mp4` | 完成動画 |
| `storyboard.md` | コンセプト、根拠、シーン構成 |
| `pdca-report.md` | サイクルごとの評価・課題・変更・結果 |
| `source/` | Remotion (React) プロジェクト、音声合成スクリプト、ビルド・検証スクリプト |
| `assets/` | 制作に使った素材（下表） |
| `previews/` | 各バージョンのコンタクトシート・キーフレーム・ffprobe / ラウドネス / 黒画面検出ログ、Codex レビュー |

### assets/

| ファイル | 由来 |
|---|---|
| `kumori-signin@2x.png` | 架空サービス「Kumori」のサインイン画面（合成）。`source/src/SourceUI.tsx` を Remotion で描画 |
| `Kumori-SignIn.patchlens/` | 上の画像に A1〜A5（うち 2 件 DO NOT CHANGE）と Z1 を付けた PatchLens プロジェクト |
| `export/` | アプリの `ExportRenderer` を使って書き出した実成果物（`annotated.png` / `instructions.md` / `annotations.json` / `manifest.json` / `README.md`） |
| `app-editor.png`, `app-preflight.png` | Debug ビルドの実アプリ画面。UI テスト起動引数でのみ表示されるパス表示の 1 行だけを塗りつぶし |

画像・音声はすべてリポジトリ内で生成したもので、第三者の素材や実ユーザーのデータは含みません。

## 再生成

前提: macOS、Node.js 22、Python 3（numpy / scipy / Pillow）、FFmpeg、Xcode（素材を作り直す場合のみ）。

```sh
cd artifacts/promo/source
npm install --cache "$TMPDIR/npmcache"
npx remotion browser ensure          # 初回のみ Chrome Headless Shell を取得
./build.sh final                     # 音声合成 → Remotion レンダー → マスタリング → out/final-master.mp4
./check.sh out/final-master.mp4 final  # ffprobe / コンタクトシート / キーフレーム / 黒画面 / ラウドネス
cp out/final-master.mp4 ../final-promo.mp4
```

- 編集: `npx remotion studio src/index.ts`
- シーンと効果音のタイミングは `src/timeline.json` に集約しており、映像と `audio/make_score.py` の両方がこれを読みます。尺を変える場合はここだけを変更します。

### 素材の作り直し（任意）

1. ソース画面: `npx remotion still src/index.ts SourceUI ../assets/kumori-signin@2x.png --scale 2`
2. 実成果物: アプリの `PatchLens/Models`・`Services`・`Utilities`・`Persistence`（`UITestSupport.swift` を除く）と、`ProjectStore().load` → `ExportRenderer().exportPackage` を呼ぶだけの小さな `main.swift` を `swiftc` でまとめてビルドし、`assets/Kumori-SignIn.patchlens` を書き出します。リポジトリ本体のコードは変更していません。
3. エディタ画面: `make build` 後、`assets/Kumori-SignIn.patchlens` をアプリコンテナの `tmp/PatchLensUITests/<UUID>/MVP.patchlens` に置き、`--patchlens-ui-test --patchlens-ui-test-run-id <UUID>` で起動して `screencapture -l <windowID>` で撮影します。

## 表現上の注意

- 提供状態は「ローカル MVP 実装済み・一般配布前」（README と LP に合わせる）。CTA は LP の GitHub ボタンと同じ「GitHub でソースを見る」です。
- 「コーディングエージェントへ、そのまま渡せる」は成果物の受け渡しを指し、エージェントの実装結果を保証するものではありません。
