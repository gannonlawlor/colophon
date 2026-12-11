# Thin wrappers around scripts/. See README.md.
.PHONY: generate build test test-optimized test-contract test-matrix test-ui test-all bench-sync

generate:
	scripts/generate.sh

build:
	scripts/build.sh

test:
	scripts/test.sh

# The same unit tests compiled with optimisation, as Release and TestFlight builds are.
test-optimized:
	scripts/test-optimized.sh

# CWA_VERSION=<image tag> runs it against that version's matrix server (test-server/matrix.sh).
test-contract:
	CWA_VERSION="$(CWA_VERSION)" scripts/test-contract.sh

# The contract suite on every version in test-server/matrix-versions.txt, then on 4.0.8.
# VERSIONS="v4.0.9" checks only the tags given (a new CWA release: one command). docs/COMPATIBILITY.md.
test-matrix:
	scripts/test-matrix.sh $(VERSIONS)

test-ui:
	scripts/test-ui.sh

# Large-library sync benchmark on a disposable server (docs/PERFORMANCE.md). BENCH_BOOKS=50000, KEEP=1.
bench-sync:
	BENCH_BOOKS="$(BENCH_BOOKS)" scripts/bench-sync.sh

test-all: test test-optimized test-contract test-ui

# Archive the Release build and upload it to TestFlight.
# Needs an app record for com.jackabee.colophon on App Store Connect and Xcode signed in to the team.
# Pass BUILD=<n> to set the build number (must increase with every upload).
.PHONY: testflight
testflight: generate
	rm -rf .build/Colophon.xcarchive .build/export
	xcodebuild -project Colophon.xcodeproj -scheme Colophon -configuration Release \
		-destination 'generic/platform=iOS' -archivePath .build/Colophon.xcarchive \
		-allowProvisioningUpdates $(if $(BUILD),CURRENT_PROJECT_VERSION=$(BUILD),) archive
	xcodebuild -exportArchive -archivePath .build/Colophon.xcarchive \
		-exportOptionsPlist scripts/ExportOptions.plist -exportPath .build/export \
		-allowProvisioningUpdates
