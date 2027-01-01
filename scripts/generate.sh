#!/bin/sh
# Regenerate Colophon.xcodeproj from project.yml (the project file is not committed).
set -eu
. "$(dirname "$0")/common.sh"
mise exec -- xcodegen generate --spec project.yml
# The app's resolved package versions are committed as Package.resolved, because the project file
# that holds them is not. After changing a dependency, build once and copy the new one back here.
SWIFTPM="Colophon.xcodeproj/project.xcworkspace/xcshareddata/swiftpm"
mkdir -p "$SWIFTPM"
command cp -f Package.resolved "$SWIFTPM/Package.resolved"
