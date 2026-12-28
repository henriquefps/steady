#!/bin/bash
# Uses the app as its owner does, on a generated card plugged in as a disk: ui-check.sh <build folder>
# It moves the pointer and types, and needs macOS's permission for UI automation, so it is meant for CI.
# Expects no real camera connected.
set -euo pipefail
cd "$(dirname "$0")/.."
work="$(mktemp -d /tmp/steady-ui.XXXXXX)"; card="/Volumes/STEADY_UI"
trap 'kill %1 2>/dev/null || true; hdiutil detach -quiet "$card" -force 2>/dev/null || true; rm -rf "$work"' EXIT
mkdir -p "$work/out" "$work/cut" "$work/quit"
scripts/sample-cards.sh "$work/cards" 4
hdiutil create -quiet -srcfolder "$work/cards/sony" -volname STEADY_UI -fs ExFAT -format UDRW "$work/card.dmg"
contents() { (cd "$card" && find PRIVATE -type f -exec stat -f '%N %m %z' {} + -exec shasum {} + | sort); }
# The app starts without a camera; the card comes a little later.
(until pgrep -x Steady >/dev/null; do sleep 0.5; done; sleep 8; hdiutil attach -quiet "$work/card.dmg"; contents > "$work/before") &
TEST_RUNNER_STEADY_UI_WORK="$work" xcodebuild test-without-building -project Steady.xcodeproj -scheme SteadyApp -destination 'platform=macOS,arch=arm64' \
  -derivedDataPath "$1" -resultBundlePath "$1/ui-$(date +%s).xcresult" | tee "$work/log" | grep -vE '^\s*$|^    t = '
contents | diff "$work/before" - || {
  echo "ui-check: the card changed. The tags of its files:" >&2
  find "$card/PRIVATE" -name '*.MP4' -exec xattr -l {} + >&2
  exit 1
}
[ "$(ls "$work/out")" = "$(printf 'C000%s\n' 2.json 2.mp4 3.json 3.mp4 4.json 4.mp4)" ] || { echo "ui-check: not the expected files:" >&2; ls -la "$work/out" >&2; exit 1; }
# The trimmed clip has the length the window showed ("keeps 0:03.9 of 0:05.0"), the other one is whole. The window works the length
# out from the start and end it shows, each rounded to a tenth, so it can be a tenth away.
length() { PATH="$HOME/.local/bin:/opt/homebrew/bin:/usr/local/bin:$PATH" ffprobe -v error -select_streams v:0 -show_entries stream=duration -of csv=p=0 "$1"; }
for pair in "C0003 $(sed -n 's/.*the window keeps 0:\([0-9.]*\) of.*/\1/p' "$work/log" | tail -1)" "C0002 8.0"; do
  read -r name wanted <<< "$pair"; made="$(length "$work/cut/$name.mp4")"
  awk -v a="$made" -v b="$wanted" 'BEGIN { exit !(b > 0 && a - b < 0.101 && b - a < 0.101) }' || { echo "ui-check: $name has $made s, the window said $wanted s" >&2; exit 1; }
done
# Quitting leaves whole clips only.
for file in "$work"/quit/*.mp4; do [ ! -e "$file" ] || [ -e "${file%.mp4}.json" ] || { echo "ui-check: unfinished $file" >&2; exit 1; }; done
echo "ui-check: ok"
