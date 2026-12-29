# Asset provenance

この文書は、PatchLensリポジトリに含まれる画像アセットの作成方法、用途、メタデータの扱いを記録します。記載対象は説明・テスト用の合成データであり、実ユーザーのスクリーンショットや個人情報を含みません。

## App icon

対象: `PatchLens/Resources/Assets.xcassets/AppIcon.appiconset/`

- 2026-07-17にAI-assisted image generationで複数案を作成し、プロジェクトの視覚言語に合う案を人が選定しました。
- 選定画像の外周を透明化し、macOS Asset Catalog向けに16〜1024pxの10ファイルへリサイズ・派生しました。
- 各PNGの寸法とalpha channel、Asset Catalogからの`AppIcon.icns`生成をローカルで検証しています。
- アイコンはPatchLens用に作成したもので、実在する第三者の製品ロゴやユーザーデータを素材としていません。

## Sample projects

対象: `samples/**/*.patchlens/images/*.png`

サンプル画像はテストfixture生成コードから作成したcode-generated assetsです。ログイン画面、ダッシュボード、設定画面はいずれも架空のUIで、実サービス、実アカウント、実ユーザーのデータを使用していません。埋め込まれたEXIFは画像寸法に関する情報のみです。

## Site

対象: `site/assets/`

- `app-editor.webp` と `sign-in.webp` は、`artifacts/promo/assets/` の `app-editor.png` と `kumori-signin@2x.png` を縮小・変換したものです。架空サービス「Kumori」の画面で、実在のサービスやユーザーのデータは含みません。
- `icon.png` は App icon の256px版です。
- `og.png` は `site/index.html` の先頭部分を撮影したものです。

## License

上記のリポジトリ所有アセットには、リポジトリと同じMIT Licenseが適用されます。
