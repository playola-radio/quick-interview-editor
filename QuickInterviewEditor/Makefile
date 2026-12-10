.PHONY: lint format format-check test test-fast screens generate

# Run SwiftLint (strict mode to match CI)
lint:
	swiftlint --strict

# Swift sources only — avoids sweeping generated files under .build/DerivedData
# (swift-format has no --exclude, so we scope by directory instead).
SWIFT_SOURCES := QuickInterviewEditor QuickInterviewEditorTests

# Auto-fix formatting issues
format:
	xcrun swift-format format -i --recursive $(SWIFT_SOURCES)

# Check formatting (fails on issues)
format-check:
	xcrun swift-format lint --strict --recursive $(SWIFT_SOURCES)

# Run the Swift Testing suite via fastlane
test:
	bundle exec fastlane mac test

# Fast local dev loop: skip code signing, reuse the default (warm) DerivedData,
# no fastlane/xcbeautify wrapper. Iterate a single suite with:
#   make test-fast ONLY=PlayolaInterviewEditorTests/TranscriptSelectionTests
# DERIVED_DATA=<dir> builds there instead of Xcode's default DerivedData.
ONLY ?=
DERIVED_DATA ?=
XCODEBUILD_TEST = xcodebuild test \
	-scheme PlayolaInterviewEditor \
	-destination 'platform=macOS' \
	CODE_SIGNING_ALLOWED=NO \
	$(if $(DERIVED_DATA),-derivedDataPath "$(DERIVED_DATA)",)

test-fast:
	$(XCODEBUILD_TEST) $(if $(ONLY),-only-testing:$(ONLY),)

# Render the screens in QuickInterviewEditorTests/ScreenRenders to PNGs in OUT,
# an absolute directory (a PR's proof; see factory/DEMO.md).
screens:
	@case "$(OUT)" in /*) ;; *) echo "usage: make screens OUT=<absolute dir>"; exit 1;; esac
	TEST_RUNNER_QIE_SCREENS_DIR="$(OUT)" $(XCODEBUILD_TEST) \
		-only-testing:PlayolaInterviewEditorTests/ScreenRenders

# Regenerate the Xcode project from project.yml
generate:
	xcodegen generate
