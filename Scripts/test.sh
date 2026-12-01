#!/usr/bin/env bash
set -euo pipefail

# Runs the Swift Testing suite. With full Xcode this is just `swift test`; with only the
# Command Line Tools, Testing.framework is installed but not on the default search path and
# its Foundation cross-import overlay is missing, so point at it and skip the overlay.

cd "$(dirname "$0")/.."
FW=/Library/Developer/CommandLineTools/Library/Developer/Frameworks

if [[ "$(xcode-select -p)" == /Library/Developer/CommandLineTools* ]]; then
    exec swift test \
        -Xswiftc -F"$FW" \
        -Xswiftc -Xfrontend -Xswiftc -disable-cross-import-overlays \
        -Xlinker -F"$FW" -Xlinker -rpath -Xlinker "$FW" \
        "$@"
else
    exec swift test "$@"
fi
