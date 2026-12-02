#!/usr/bin/env bash
# Build Factrack Player and open it in the Apple TV simulator on this Mac. No Apple TV or signing needed.
#   scripts/run-on-mac.sh          the real app (sign in with Plex)
#   scripts/run-on-mac.sh --demo   straight into the demo video with trivia notes (no Plex)
# Needs Xcode (with the tvOS simulator, Xcode > Settings > Components) and Homebrew.
set -euo pipefail
cd "$(dirname "$0")/.."
ARGS=()
[ "${1:-}" = "--demo" ] && ARGS=(-demo)
BUNDLE=io.github.cmgfender.factrack-player

xcodebuild -version >/dev/null 2>&1 || { echo "Install Xcode from the App Store first, then run: sudo xcode-select -s /Applications/Xcode.app"; exit 1; }
command -v xcodegen >/dev/null || { echo "Installing XcodeGen…"; brew install xcodegen; }

echo "Generating the Xcode project…"
(cd App && xcodegen generate --quiet)

DEVICE=$(xcrun simctl list devices available -j | python3 -c '
import json, sys
d = json.load(sys.stdin)["devices"]
tv = [x for rt, xs in sorted(d.items()) if "tvOS" in rt for x in xs]
best = [x for x in tv if "4K" in x["name"]] or tv
print(best[-1]["udid"] if best else "")')
if [ -z "$DEVICE" ]; then
  echo "No Apple TV simulator found. Downloading the tvOS platform (a few GB)…"
  xcodebuild -downloadPlatform tvOS
  exec "$0" "$@"
fi

echo "Building (the first build takes a minute or two)…"
xcodebuild -project App/FactrackPlayer.xcodeproj -scheme FactrackPlayer -configuration Debug \
  -destination "id=$DEVICE" -derivedDataPath App/build CODE_SIGNING_ALLOWED=NO -quiet build

echo "Starting the Apple TV simulator…"
xcrun simctl boot "$DEVICE" 2>/dev/null || true
# Newer Xcode calls the simulator app "Device Hub"; older ones call it "Simulator".
open -a "Device Hub" 2>/dev/null || open -a Simulator 2>/dev/null || echo "Could not open the simulator window; the app still runs."
xcrun simctl bootstatus "$DEVICE" -b >/dev/null
xcrun simctl install "$DEVICE" App/build/Build/Products/Debug-appletvsimulator/FactrackPlayer.app
xcrun simctl terminate "$DEVICE" "$BUNDLE" 2>/dev/null || true
xcrun simctl launch "$DEVICE" "$BUNDLE" ${ARGS[@]+"${ARGS[@]}"} >/dev/null
echo "Running. In the Apple TV window (Device Hub or Simulator), use the arrow keys and Return (Esc is Menu), or Window > Show Apple TV Remote."
