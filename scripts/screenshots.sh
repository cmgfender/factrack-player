#!/usr/bin/env bash
# Install the built app in a tvOS Simulator and take screenshots of a few screens.
# Usage: scripts/screenshots.sh path/to/FactrackPlayer.app out_dir
set -uo pipefail
APP="$1"; OUT="${2:-screenshots}"
mkdir -p "$OUT"
BUNDLE=io.github.cmgfender.factrack-player
DEVICE=$(xcrun simctl list devices available -j | python3 -c '
import json, sys
d = json.load(sys.stdin)["devices"]
tv = [x for rt, xs in d.items() if "tvOS" in rt for x in xs]
best = [x for x in tv if "4K" in x["name"]] or tv
print(best[-1]["udid"] if best else "")')
if [ -z "$DEVICE" ]; then echo "No tvOS simulator available"; xcrun simctl list runtimes; exit 1; fi
xcrun simctl boot "$DEVICE" || true
xcrun simctl bootstatus "$DEVICE" -b
xcrun simctl install "$DEVICE" "$APP"

shot() {  # name, seconds to wait, launch args...
  local name="$1" wait="$2"; shift 2
  xcrun simctl terminate "$DEVICE" "$BUNDLE" 2>/dev/null || true
  xcrun simctl launch "$DEVICE" "$BUNDLE" "$@"
  sleep "$wait"
  xcrun simctl io "$DEVICE" screenshot "$OUT/$name.png"
}

shot 01-where-is-your-media 10
shot 01b-plex-sign-in 12 -choose-plex
shot 01c-jellyfin-sign-in 8 -choose-jellyfin
shot 02-notes 8 -demo-notes
shot 03-proof 8 -demo-notes -demo-proof
xcrun simctl terminate "$DEVICE" "$BUNDLE" 2>/dev/null || true
xcrun simctl launch "$DEVICE" "$BUNDLE" -demo
for t in 08 14 30 36; do
  sleep 6
  xcrun simctl io "$DEVICE" screenshot "$OUT/04-demo-playback-$t.png"
done
ls -la "$OUT"
