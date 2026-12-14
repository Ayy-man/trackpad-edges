#!/bin/bash
# Builds "build/Trackpad Edges.app": release binary, Info.plist, icon, ad hoc signature.
#
#   scripts/build-app.sh             build and verify the app
#   scripts/build-app.sh --install   also copy it to /Applications (quits a running copy, does not launch)
#
# SCRATCH_PATH=<dir> uses another SwiftPM build folder (default .build).
set -euo pipefail
cd "$(dirname "$0")/.."

APP_NAME="Trackpad Edges"
EXECUTABLE="TrackpadEdges"
BUNDLE_ID="local.trackpad-edges"
APP="build/$APP_NAME.app"
INSTALLED="/Applications/$APP_NAME.app"

INSTALL=0
for arg in "$@"; do
  case "$arg" in
    --install) INSTALL=1 ;;
    *) echo "usage: scripts/build-app.sh [--install]" >&2; exit 2 ;;
  esac
done

# --disable-sandbox: SwiftPM's own build sandbox cannot nest inside another sandbox.
BUILD=(swift build -c release --disable-sandbox)
if [ -n "${SCRATCH_PATH:-}" ]; then BUILD+=(--scratch-path "$SCRATCH_PATH"); fi

echo "Building release..."
"${BUILD[@]}"
BINARY="$("${BUILD[@]}" --show-bin-path)/$EXECUTABLE"
[ -x "$BINARY" ] || { echo "no binary at $BINARY" >&2; exit 1; }
[ -f Resources/AppIcon.icns ] || { echo "Resources/AppIcon.icns is missing (run: swift scripts/make-icon.swift)" >&2; exit 1; }
plutil -lint Resources/Info.plist >/dev/null

echo "Assembling $APP..."
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BINARY" "$APP/Contents/MacOS/$EXECUTABLE"
cp Resources/Info.plist "$APP/Contents/Info.plist"
cp Resources/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"
printf 'APPL????' > "$APP/Contents/PkgInfo"

echo "Signing (ad hoc)..."
codesign --force -s - --identifier "$BUNDLE_ID" "$APP"
codesign --verify --deep --strict --verbose=2 "$APP"
echo "Built $APP"

if [ "$INSTALL" = 1 ]; then
  if pgrep -x "$EXECUTABLE" >/dev/null; then
    echo "Quitting the running copy..."
    pkill -TERM -x "$EXECUTABLE" || true
    for _ in $(seq 1 50); do
      pgrep -x "$EXECUTABLE" >/dev/null || break
      sleep 0.1
    done
    if pgrep -x "$EXECUTABLE" >/dev/null; then
      echo "It did not quit; stopping it." >&2
      pkill -KILL -x "$EXECUTABLE" || true
      sleep 0.3
    fi
  fi
  echo "Installing to $INSTALLED..."
  rm -rf "$INSTALLED"
  ditto "$APP" "$INSTALLED"
  codesign --verify --deep --strict "$INSTALLED"
  echo "Installed. Open \"$APP_NAME\" from Applications to start it."
fi
