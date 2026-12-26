#!/bin/bash
# Builds everything and runs every test, then lists the tests this machine could not run, and why.
# STEADY_CLIPS_DIR adds the tests on real clips. See "Commands" in CLAUDE.md for what runs where.
set -euo pipefail
cd "$(dirname "$0")/.."
for tool in ffmpeg ffprobe; do
  PATH="$HOME/.local/bin:/opt/homebrew/bin:/usr/local/bin:$PATH" command -v "$tool" >/dev/null || { echo "verify: $tool is needed: brew install ffmpeg" >&2; exit 2; }
done
log="$(mktemp)"; trap 'rm -f "$log"' EXIT
swift build
# One test at a time: they encode.
swift test --no-parallel 2>&1 | tee "$log"
echo
if grep -q ' skipped' "$log"; then
  echo "NOT RUN on this machine:"
  grep ' skipped' "$log" | sort -u
else
  echo "Every test ran."
fi
