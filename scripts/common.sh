# Shared settings for the scripts in this directory. Source it; do not run it.
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
SIMULATOR="${SIMULATOR:-iPhone 18 Pro}"
DESTINATION="${DESTINATION:-platform=iOS Simulator,name=$SIMULATOR}"
DERIVED_DATA="$ROOT/.build/DerivedData"
cd "$ROOT"

# xcbeautify is optional; plain output otherwise.
xcpretty_filter() {
  if command -v xcbeautify >/dev/null 2>&1; then xcbeautify --quiet; else cat; fi
}
