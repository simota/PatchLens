SCHEME = PatchLens
DESTINATION = platform=macOS
CONFIG ?= Debug
DERIVED = build
APP = $(DERIVED)/Build/Products/$(CONFIG)/PatchLens.app
ARCHIVE = $(DERIVED)/PatchLens.xcarchive
EXPORT_DIR = $(DERIVED)/export
DEVELOPMENT_TEAM ?=
CODE_SIGN_IDENTITY ?= Developer ID Application
NOTARY_PROFILE ?=

RESOLVED_DEVELOPMENT_TEAM = $(shell DEVELOPMENT_TEAM="$(DEVELOPMENT_TEAM)" CODE_SIGN_IDENTITY="$(CODE_SIGN_IDENTITY)" scripts/distribution-preflight.sh team)
RESOLVED_CODE_SIGN_IDENTITY = $(shell DEVELOPMENT_TEAM="$(DEVELOPMENT_TEAM)" CODE_SIGN_IDENTITY="$(CODE_SIGN_IDENTITY)" scripts/distribution-preflight.sh identity)

CLI_BIN = $(DERIVED)/Build/Products/$(CONFIG)/patchlens

.DEFAULT_GOAL := help
.PHONY: help project build test samples verify-fixtures run release app archive release-check distribution-preflight distribution-signing-test archive-distribution export notarize-preflight clean cli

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
	PATCHLENS_SAMPLE_OUT="$(PWD)/samples" xcodebuild test \
		-project PatchLens.xcodeproj -scheme $(SCHEME) -destination '$(DESTINATION)' \
		-only-testing:PatchLensTests/SampleProjectGeneratorTests
	rm -rf "$(PWD)/samples/AllAnnotations-Single.patchlens" \
		"$(PWD)/samples/BeforeAfter.patchlens" "$(PWD)/samples/Variants.patchlens"
	cp -R "$(SAMPLE_STAGING)/." "$(PWD)/samples/"
	@echo "Samples written to: $(PWD)/samples"

FIXTURE_STAGING = $(HOME)/Library/Containers/com.patchlens.PatchLens/Data/Library/Caches/patchlens-verify-fixtures

verify-fixtures: project ## patchlens verify の golden fixture（PatchLensTests/Fixtures/VerifyGoldenFixtures）を再生成し、手動検証用の実パッケージを fixtures/verify に書き出す
	# make samples と同じ理由（App Sandbox）で、テストホストはコンテナ内 Caches にのみ書ける。
	# そこへ生成させた後、サンドボックス外の make が golden JSON と実パッケージを振り分けてコピーする。
	PATCHLENS_VERIFY_FIXTURE_OUT="$(FIXTURE_STAGING)" xcodebuild test \
		-project PatchLens.xcodeproj -scheme $(SCHEME) -destination '$(DESTINATION)' \
		-only-testing:PatchLensTests/VerifyGoldenFixtureTests/testRecordGoldenFixtures
	cp -R "$(FIXTURE_STAGING)/golden/." "$(PWD)/PatchLensTests/Fixtures/VerifyGoldenFixtures/"
	rm -rf "$(PWD)/fixtures/verify"
	mkdir -p "$(PWD)/fixtures/verify"
	cp -R "$(FIXTURE_STAGING)/packages/." "$(PWD)/fixtures/verify/"
	@echo "Golden JSON synced to: $(PWD)/PatchLensTests/Fixtures/VerifyGoldenFixtures"
	@echo "Runnable reference packages (git-ignored) written to: $(PWD)/fixtures/verify"

cli: project ## ヘッドレス verify CLI（patchlens）をビルドしてバイナリパスを表示
	xcodebuild build -project PatchLens.xcodeproj -scheme PatchLensVerifyCLI \
		-configuration $(CONFIG) -derivedDataPath $(DERIVED) -destination '$(DESTINATION)'
	@echo "CLI binary: $(CLI_BIN)"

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

notarize-preflight: ## notarization 用 Keychain profile の存在だけを検証（送信しない）
	NOTARY_PROFILE="$(NOTARY_PROFILE)" scripts/distribution-preflight.sh notarization

clean: ## 生成物（.xcodeproj / build / DerivedData）を削除
	rm -rf PatchLens.xcodeproj build DerivedData
