#!/bin/bash
# Local Mac gate, including the four CI checks. No installation or device tests.
set -euo pipefail
cd "$(dirname "$0")/.."
export DEVELOPER_DIR=${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}
logs=$(mktemp -d /tmp/voxchord-core.XXXXXX)
trap 'rm -rf "$logs"' EXIT
SECONDS=0

check() {
    local name=$1 start=$SECONDS
    shift
    if "$@" >"$logs/$name" 2>&1; then
        printf 'PASS %s (%ss)\n' "$name" "$((SECONDS-start))"
        grep -E 'Summary:|Executed [0-9]+ tests, with|^Ran [0-9]+ tests' "$logs/$name" | tail -1 || true
        grep -E 'warning:|error:' "$logs/$name" || true
    else
        printf 'FAIL %s\n' "$name" >&2
        cat "$logs/$name" >&2
        return 1
    fi
}

# Check generated resources before the build can refresh them.
check l10n ./scripts/test-l10n.sh
check mac ./scripts/build-mac.sh & mac=$!
check voice-engine ./scripts/test-voice-engine.sh & voice=$!
check polish-effect ./scripts/test-polish-effect.sh & effect=$!
(
    check swift swift test
    for suite in input asr polish text-history; do
        check "$suite" "./scripts/test-$suite.sh"
    done
    check site python3 tools/check-site.py
    check updater python3 -m unittest discover -s tests/Updater
) & logic=$!
status=0
for pid in "$mac" "$voice" "$effect" "$logic"; do
    wait "$pid" || status=1
done
printf 'Core gate completed in %ss\n' "$SECONDS"
exit "$status"
