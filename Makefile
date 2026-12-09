# Thin wrappers around scripts/. See README.md.
.PHONY: generate build build-store test test-optimized test-contract test-ui test-all

generate:
	scripts/generate.sh

build:
	scripts/build.sh

# The Store configuration (no Shelfmark); fails if Shelfmark symbols or strings remain.
build-store:
	scripts/build-store.sh

test:
	scripts/test.sh

# The same unit tests compiled with optimisation, as Release and TestFlight builds are.
test-optimized:
	scripts/test-optimized.sh

test-contract:
	scripts/test-contract.sh

test-ui:
	scripts/test-ui.sh

test-all: test test-optimized test-contract test-ui

# Archive the personal (Release) variant and upload it to TestFlight.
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
