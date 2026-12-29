SCHEME = PatchLens
DESTINATION = platform=macOS
CONFIG ?= Debug
DERIVED = build
APP = $(DERIVED)/Build/Products/$(CONFIG)/PatchLens.app
ARCHIVE = $(DERIVED)/PatchLens.xcarchive
EXPORT_DIR = $(DERIVED)/export
DIST_DIR = $(DERIVED)/dist
DEVELOPMENT_TEAM ?=
CODE_SIGN_IDENTITY ?= Developer ID Application
NOTARY_PROFILE ?=

RESOLVED_DEVELOPMENT_TEAM = $(shell DEVELOPMENT_TEAM="$(DEVELOPMENT_TEAM)" CODE_SIGN_IDENTITY="$(CODE_SIGN_IDENTITY)" scripts/distribution-preflight.sh team)
RESOLVED_CODE_SIGN_IDENTITY = $(shell DEVELOPMENT_TEAM="$(DEVELOPMENT_TEAM)" CODE_SIGN_IDENTITY="$(CODE_SIGN_IDENTITY)" scripts/distribution-preflight.sh identity)

CLI_BIN = $(DERIVED)/Build/Products/$(CONFIG)/patchlens

.DEFAULT_GOAL := help
.PHONY: help project build test samples verify-fixtures verify-fixture-staging run release app archive release-check distribution-preflight distribution-signing-test archive-distribution export dist release-test notarize-preflight clean cli cli-test cli-driver-test export-validation-test review-test portable-swift-test architecture-check repo-contracts-check schema-check hygiene-check references-check portable-checks verify verify-status verify-test

help: ## このヘルプを表示
	@echo "PatchLens — make targets:"
	@grep -E '^[a-zA-Z_-]+:.*## ' $(MAKEFILE_LIST) \
		| awk 'BEGIN {FS = ":.*## "} {printf "  \033[36m%-10s\033[0m %s\n", $$1, $$2}'

project: ## project.yml から .xcodeproj を再生成（XcodeGen）
	xcodegen generate

build: project ## ビルド（macOS, CONFIG=Debug/Release）
	xcodebuild build -project PatchLens.xcodeproj -scheme $(SCHEME) \
		-configuration $(CONFIG) -derivedDataPath $(DERIVED) -destination '$(DESTINATION)'

test: project ## ユニット + UI テストを実行
	xcodebuild test -project PatchLens.xcodeproj -scheme $(SCHEME) -destination '$(DESTINATION)'

SAMPLE_STAGING = $(HOME)/Library/Containers/com.patchlens.PatchLens/Data/Library/Caches/patchlens-samples

samples: project ## samples/ に確認用 .patchlens を再生成（SampleProjectGeneratorTests のみ実行）
	# App Sandbox 下のテストホストはコンテナ内 Caches にのみ書ける。そこへ生成させた後、
	# サンドボックス外の make がリポジトリの samples/ へコピーする。
	# 生成テストが skip された場合に、前回の staging でコミット対象を置き換えない。
	rm -rf "$(SAMPLE_STAGING)"
	PATCHLENS_SAMPLE_OUT="$(CURDIR)/samples" xcodebuild test \
		-project PatchLens.xcodeproj -scheme $(SCHEME) -destination '$(DESTINATION)' \
		-only-testing:PatchLensTests/SampleProjectGeneratorTests
	@for sample in AllAnnotations-Single BeforeAfter Variants FirstContract FirstContract-BeforeAfter FirstContract-Variants; do \
		test -f "$(SAMPLE_STAGING)/$$sample.patchlens/project.json" || \
			{ echo "Sample was not generated: $$sample.patchlens" >&2; exit 1; }; \
	done
	@for file in annotated.png instructions.md annotations.json; do \
		test -f "$(SAMPLE_STAGING)/FirstContract-export/$$file" || \
			{ echo "Sample export was not generated: FirstContract-export/$$file" >&2; exit 1; }; \
	done
	rm -rf "$(CURDIR)/samples/AllAnnotations-Single.patchlens" \
		"$(CURDIR)/samples/BeforeAfter.patchlens" "$(CURDIR)/samples/Variants.patchlens" \
		"$(CURDIR)/samples/FirstContract.patchlens" "$(CURDIR)/samples/FirstContract-BeforeAfter.patchlens" \
		"$(CURDIR)/samples/FirstContract-Variants.patchlens" "$(CURDIR)/site/first-contract"
	cp -R "$(SAMPLE_STAGING)/"*.patchlens "$(CURDIR)/samples/"
	# サイトの「3つは、別々の資料ではない。」節は、同梱見本の実エクスポートをそのまま載せる。
	mkdir -p "$(CURDIR)/site/first-contract"
	cp "$(SAMPLE_STAGING)/FirstContract-export/annotated.png" \
		"$(SAMPLE_STAGING)/FirstContract-export/instructions.md" \
		"$(SAMPLE_STAGING)/FirstContract-export/annotations.json" "$(CURDIR)/site/first-contract/"
	@echo "Samples written to: $(CURDIR)/samples (site export: $(CURDIR)/site/first-contract)"

FIXTURE_STAGING = $(HOME)/Library/Containers/com.patchlens.PatchLens/Data/Library/Caches/patchlens-verify-fixtures

verify-fixture-staging: project
	# make samples と同じ理由（App Sandbox）で、テストホストはコンテナ内 Caches にのみ書ける。
	# 生成テストが実行されなかった場合に、前回の fixture を検証へ流用しない。
	rm -rf "$(FIXTURE_STAGING)/golden" "$(FIXTURE_STAGING)/packages"
	# 通常は 5 fixture で 1 分弱。停止した場合に CI ジョブ全体の上限（40 分）まで黙って待たず、
	# xcodebuild のテスト時間制限で失敗させ、停止箇所の診断を結果に残す（テスト自体は緩めない）。
	PATCHLENS_VERIFY_FIXTURE_OUT="$(FIXTURE_STAGING)" xcodebuild test \
		-project PatchLens.xcodeproj -scheme $(SCHEME) -destination '$(DESTINATION)' \
		-test-timeouts-enabled YES -default-test-execution-time-allowance 300 \
		-only-testing:PatchLensTests/VerifyGoldenFixtureTests/testRecordGoldenFixtures

verify-fixtures: verify-fixture-staging ## patchlens verify の golden fixture（PatchLensTests/Fixtures/VerifyGoldenFixtures）を再生成し、手動検証用の実パッケージを fixtures/verify に書き出す
	# 明示的な再生成時だけ、staging の golden JSON をコミット対象へ反映する。
	cp -R "$(FIXTURE_STAGING)/golden/." "$(CURDIR)/PatchLensTests/Fixtures/VerifyGoldenFixtures/"
	rm -rf "$(CURDIR)/fixtures/verify"
	mkdir -p "$(CURDIR)/fixtures/verify"
	cp -R "$(FIXTURE_STAGING)/packages/." "$(CURDIR)/fixtures/verify/"
	@echo "Golden JSON synced to: $(CURDIR)/PatchLensTests/Fixtures/VerifyGoldenFixtures"
	@echo "Runnable reference packages (git-ignored) written to: $(CURDIR)/fixtures/verify"

cli: project ## ヘッドレス verify CLI（patchlens）をビルドしてバイナリパスを表示
	xcodebuild build -project PatchLens.xcodeproj -scheme PatchLensVerifyCLI \
		-configuration $(CONFIG) -derivedDataPath $(DERIVED) -destination '$(DESTINATION)'
	@echo "CLI binary: $(CLI_BIN)"

cli-test: cli verify-fixture-staging ## 実CLIのstdout/stderr・終了コードを既存goldenと照合（Python 3標準ライブラリを使用）
	# コミット済み golden は上書きせず、CLI 専用 main.swift を含む実行ファイルを検証する。
	python3 scripts/check_cli_contract.py "$(CLI_BIN)" "$(FIXTURE_STAGING)/packages"

cli-driver-test: ## CLI契約検証スクリプトの検出能力を合成プロセスで検証（Xcode不要）
	python3 -B -m unittest discover -s scripts -p 'test_cli_contract_driver.py'

export-validation-test: ## 書き出し束の読み取り専用検証CLIを実データ・異常入力で検証（Xcode不要）
	python3 -B -m unittest discover -s scripts -p 'test_*validation.py'

review-test: ## オフラインレビュー生成・記録・指摘出力を検証（Python 3.9+、Node.js 18+、Xcode不要）
	python3 -B -m unittest discover -s scripts -p 'test_review_export.py'
	node --test scripts/test_review_core.cjs scripts/test_review_merge.cjs scripts/test_review_workflow.cjs
	node --check scripts/review_assets/review_ui.js

run: build ## ビルドしてアプリを起動（CONFIG=Release で Release 版）
	open "$(APP)"

release: ## Release 構成でビルド（最適化済みバイナリ）
	$(MAKE) build CONFIG=Release

app: release ## .app バンドルをビルドしてパスを表示（Release）
	@echo "App bundle: $(DERIVED)/Build/Products/Release/PatchLens.app"

archive: project ## 配布用 .xcarchive を作成（build/PatchLens.xcarchive）
	xcodebuild archive -project PatchLens.xcodeproj -scheme $(SCHEME) \
		-configuration Release -destination '$(DESTINATION)' \
		-archivePath $(ARCHIVE)
	@echo "Archive: $(ARCHIVE)"

release-check: archive ## ローカル archive の構造・署名・Hardened Runtime を検証
	scripts/release-check.sh "$(ARCHIVE)/Products/Applications/PatchLens.app"

distribution-preflight: ## Developer ID 署名のローカル前提を検証（ネットワークアクセスなし）
	DEVELOPMENT_TEAM="$(DEVELOPMENT_TEAM)" CODE_SIGN_IDENTITY="$(CODE_SIGN_IDENTITY)" \
		scripts/distribution-preflight.sh signing

distribution-signing-test: ## Developer ID 署名IDの選択ロジックをfixtureで検証
	scripts/test-distribution-signing.sh

archive-distribution: project distribution-preflight ## Developer ID 署名済み archive を作成（資格情報必須）
	xcodebuild archive -project PatchLens.xcodeproj -scheme $(SCHEME) \
		-configuration Release -destination '$(DESTINATION)' \
		-archivePath $(ARCHIVE) DEVELOPMENT_TEAM="$(RESOLVED_DEVELOPMENT_TEAM)" \
		CODE_SIGN_STYLE=Manual CODE_SIGN_IDENTITY="$(RESOLVED_CODE_SIGN_IDENTITY)" \
		CODE_SIGN_INJECT_BASE_ENTITLEMENTS=NO OTHER_CODE_SIGN_FLAGS="--timestamp"
	@echo "Distribution archive: $(ARCHIVE)"

export: archive-distribution ## Developer ID archive から配布用 .app を書き出す（ネットワークアクセスなし）
	xcodebuild -exportArchive -archivePath $(ARCHIVE) \
		-exportPath $(EXPORT_DIR) -exportOptionsPlist ExportOptions.plist
	@echo "Exported: $(EXPORT_DIR)/PatchLens.app"
	scripts/release-check.sh "$(EXPORT_DIR)/PatchLens.app" --distribution

dist: export ## 公証・staple 済みの配布用 zip と SHA-256 を build/dist に作成（資格情報必須、Apple へ送信）
	scripts/release.sh package "$(EXPORT_DIR)/PatchLens.app" "$(DIST_DIR)"

release-test: ## タグ照合・公証・zip 化の手順を偽の Apple コマンドで検証（Xcode不要）
	python3 -B -m unittest discover -s scripts -p 'test_release.py'

notarize-preflight: ## notarization 用 Keychain profile の存在だけを検証（送信しない）
	NOTARY_PROFILE="$(NOTARY_PROFILE)" scripts/distribution-preflight.sh notarization

clean: ## 生成物（.xcodeproj / build / DerivedData）を削除
	rm -rf PatchLens.xcodeproj build DerivedData

architecture-check: ## レイヤーの依存方向（View → ViewModel → Service、CLI 共有ソース）を静的に検査（Xcode不要）
	python3 -B -m unittest discover -s scripts -p 'test_architecture_check.py'
	python3 -B scripts/check_architecture.py

repo-contracts-check: ## リポジトリ設定・entitlements・追跡禁止物・見本整合・相対リンクを検証（Xcode不要）
	python3 -B -m unittest discover -s scripts -p 'test_repo_contracts.py'
	python3 -B scripts/check_repo_contracts.py

schema-check: ## JSON Schema・書式（2スペース/lowerCamelCase）・Swift/Schema/Python三者同期を検証（Xcode不要）
	python3 -B -m unittest discover -s scripts -p 'test_schemas.py'
	python3 -B scripts/check_schemas.py

hygiene-check: ## 秘密情報・個人ローカルパス・見本自己完結性を検証（Xcode不要）
	python3 -B -m unittest discover -s scripts -p 'test_hygiene.py'
	python3 -B scripts/check_hygiene.py

portable-checks: cli-driver-test distribution-signing-test release-test export-validation-test review-test architecture-check repo-contracts-check schema-check hygiene-check references-check verify-test ## Xcode 不要のポータブル検証を一括実行

references-check: ## コメント・文書内の参照（docs/spec/NN・パス・Swiftファイル名・make ターゲット・要件ラベル）の実在を検証（Xcode不要）
	python3 -B -m unittest discover -s scripts -p 'test_references.py'
	python3 -B scripts/check_references.py

verify-test: ## make verify の検査選択・失敗抜粋の回帰テスト（Xcode不要）
	python3 -B -m unittest discover -s scripts -p 'test_verify.py'

verify: ## 変更に関係する検査だけを実行し PASS/FAIL/NOT_RUN を版つきで報告（ARGS=--all で全検査、ログは build/verify/）
	@python3 -B scripts/verify.py $(ARGS)

verify-status: ## 直近の make verify の結果が現在の作業ツリーに対して有効かを表示
	@python3 -B scripts/verify.py --status

portable-swift-test: ## Xcode なしで、Foundation だけで動く Swift のモデル・出力・保存のテストを実行（SWIFT_BIN で toolchain 指定可）
	scripts/portable-swift-test.sh
