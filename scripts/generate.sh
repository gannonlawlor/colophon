#!/bin/sh
# Regenerate Colophon.xcodeproj from project.yml (the project file is not committed).
set -eu
. "$(dirname "$0")/common.sh"
mise exec -- xcodegen generate --spec project.yml
