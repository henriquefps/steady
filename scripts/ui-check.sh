#!/bin/bash
# Uses the app as its owner does, on a generated card plugged in as a disk: ui-check.sh <build folder>
# It moves the pointer and types, and needs macOS's permission for UI automation, so it is meant for CI.
# Expects no real camera connected.
set -euo pipefail
cd "$(dirname "$0")/.."
work="$(mktemp -d /tmp/steady-ui.XXXXXX)"; card="/Volumes/STEADY_UI"
trap 'kill %1 2>/dev/null || true; hdiutil detach -quiet "$card" -force 2>/dev/null || true; rm -rf "$work"' EXIT
mkdir -p "$work/out" "$work/quit"
scripts/sample-cards.sh "$work/cards" 4
hdiutil create -quiet -srcfolder "$work/cards/sony" -volname STEADY_UI -fs ExFAT -format UDRW "$work/card.dmg"
contents() { (cd "$card" && find PRIVATE -type f -exec stat -f '%N %m %z' {} + -exec shasum {} + | sort); }
# The app starts without a camera; the card comes a little later.
(until pgrep -x Steady >/dev/null; do sleep 0.5; done; sleep 8; hdiutil attach -quiet "$work/card.dmg"; contents > "$work/before") &
TEST_RUNNER_STEADY_UI_WORK="$work" xcodebuild test-without-building -project Steady.xcodeproj -scheme SteadyApp -destination 'platform=macOS,arch=arm64' \
  -derivedDataPath "$1" -resultBundlePath "$1/ui-$(date +%s).xcresult" | grep -vE '^\s*$|^    t = '
contents | diff "$work/before" - || {
  echo "ui-check: the card changed. The tags of its files:" >&2
  find "$card/PRIVATE" -name '*.MP4' -exec xattr -l {} + >&2
  exit 1
}
[ "$(ls "$work/out")" = "$(printf 'C000%s\n' 2.json 2.mp4 3.json 3.mp4 4.json 4.mp4)" ] || { echo "ui-check: not the expected files:" >&2; ls -la "$work/out" >&2; exit 1; }
# Quitting leaves whole clips only.
for file in "$work"/quit/*.mp4; do [ ! -e "$file" ] || [ -e "${file%.mp4}.json" ] || { echo "ui-check: unfinished $file" >&2; exit 1; }; done
echo "ui-check: ok"
