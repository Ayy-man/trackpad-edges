#!/bin/bash
# Runs the unit tests. Works with only the Command Line Tools installed (no Xcode):
# Swift Testing lives outside the default search path there, so point the compiler at it.
set -euo pipefail
cd "$(dirname "$0")/.."
F=/Library/Developer/CommandLineTools/Library/Developer/Frameworks
P=/Library/Developer/CommandLineTools/usr/lib/swift/host/plugins/testing
EXTRA=()
if [ -d "$F/Testing.framework" ] && ! xcodebuild -version >/dev/null 2>&1; then
  EXTRA=(-Xswiftc "-F$F" -Xlinker "-F$F" -Xlinker -rpath -Xlinker "$F" -Xswiftc -plugin-path -Xswiftc "$P")
fi
# --disable-sandbox: SwiftPM's own build sandbox cannot nest inside another sandbox.
exec swift test --disable-sandbox "${EXTRA[@]}" "$@"
