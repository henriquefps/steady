#!/bin/bash
# Builds everything, the app included, and runs every test, then lists what this machine could not run, and why.
# STEADY_CLIPS_DIR adds the tests on real clips. STEADY_UI_CHECK=1 adds the check that uses the app with the pointer and
# the keyboard, as CI does. See "Commands" in CLAUDE.md for what runs where.
set -euo pipefail
cd "$(dirname "$0")/.."
for tool in ffmpeg ffprobe xcodegen; do
  PATH="$HOME/.local/bin:/opt/homebrew/bin:/usr/local/bin:$PATH" command -v "$tool" >/dev/null || { echo "verify: $tool is needed: brew install ffmpeg xcodegen" >&2; exit 2; }
done
log="$(mktemp)"; trap 'rm -f "$log"' EXIT
swift build
# One test at a time: they encode.
swift test --no-parallel 2>&1 | tee "$log"

xcodegen generate --quiet
xcodebuild build-for-testing -quiet -project Steady.xcodeproj -scheme SteadyApp -destination 'platform=macOS,arch=arm64' -derivedDataPath build/app
python3 scripts/strings-check.py build/app
if [ "${CI:-}${STEADY_UI_CHECK:-}" != "" ]; then
  scripts/ui-check.sh build/app
else
  echo "UI check skipped: it takes over the pointer and the keyboard (STEADY_UI_CHECK=1 runs it)" >> "$log"
fi
echo
if grep -q ' skipped' "$log"; then
  echo "NOT RUN on this machine:"
  grep ' skipped' "$log" | sort -u
else
  echo "Every test ran."
fi
