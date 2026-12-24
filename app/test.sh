#!/bin/bash
# Unit tests: no microphone, no windows, no servers, and none of your own data
# (they run with an empty home folder). Extra arguments go to `swift test`.
set -euo pipefail
cd "$(dirname "$0")"
if [ -z "${SDKROOT:-}" ] && ! find "$(xcode-select -p)" -name "libSwiftUIMacros*" 2>/dev/null | grep -q .; then
    OLDER=$(ls -d /Library/Developer/CommandLineTools/SDKs/MacOSX{26,15,14}.*.sdk 2>/dev/null | head -1 || true)
    if [ -n "$OLDER" ]; then export SDKROOT="$OLDER"; fi
fi
SAFE_HOME=$(mktemp -d)
trap 'rm -rf "$SAFE_HOME"' EXIT
CFFIXED_USER_HOME="$SAFE_HOME" swift test "$@"
