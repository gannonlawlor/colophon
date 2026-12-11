#!/bin/bash
# The version test matrix: for every tag in test-server/matrix-versions.txt (or the tags given as
# arguments), bring up a short-lived server of that version, seed it, run the whole contract suite
# against it (every step, even after a failure) and remove the server again. Then the everyday
# server (4.0.8) through `make test-contract`. One tag at a time; prints a summary.
# Results and their reading: docs/COMPATIBILITY.md. Logs: .cache/matrix/<tag>-check.log.
set -uo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"
if [ ! -f .env.test ]; then echo "No .env.test: matrix skipped." >&2; exit 0; fi
if [ $# -gt 0 ]; then tags=("$@"); else
  mapfile_compat() { grep -v '^[[:space:]]*#' test-server/matrix-versions.txt | awk 'NF { print $1 }'; }
  tags=()
  while IFS= read -r t; do tags+=("$t"); done < <(mapfile_compat)
fi
summary=()
failed=0
for tag in "${tags[@]}"; do
  echo "=== CWA $tag"
  if test-server/matrix.sh check "$tag"; then summary+=("$tag: all steps passed"); else
    failed=1
    steps="$(grep '^== step FAILED' ".cache/matrix/$(echo "$tag" | tr '[:upper:]' '[:lower:]')${MATRIX_INSTANCE:+-$MATRIX_INSTANCE}-check.log" 2>/dev/null | sed 's/^== step FAILED: //' | paste -sd ';' -)"
    summary+=("$tag: FAILED ${steps:-before the suite (start or seed; see the log)}")
  fi
done
if [ "${MATRIX_SKIP_MAIN:-0}" != 1 ]; then
  echo "=== CWA 4.0.8 (everyday server)"
  if scripts/test-contract.sh; then summary+=("v4.0.8: all steps passed"); else failed=1; summary+=("v4.0.8: FAILED"); fi
fi
echo
echo "Version matrix:"
printf '  %s\n' "${summary[@]}"
exit $failed
