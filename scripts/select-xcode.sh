#!/usr/bin/env bash
# Selects the newest stable Xcode installed on a GitHub-hosted macOS runner.
set -euo pipefail
if [ -n "${XCODE_PATH:-}" ] && [ -d "$XCODE_PATH" ]; then
  CHOSEN="$XCODE_PATH"
else
  CHOSEN=$(ls -d /Applications/Xcode_*.app 2>/dev/null | grep -viE "beta|rc" | sort -V | tail -1 || true)
  [ -z "$CHOSEN" ] && CHOSEN=/Applications/Xcode.app
fi
sudo xcode-select -s "$CHOSEN/Contents/Developer"
xcodebuild -version
swift --version
