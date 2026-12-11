#!/usr/bin/env bash
# Prints a Markdown build report. Usage: build-report.sh <unsigned|signed> <world-step-outcome>
KIND="${1:-unsigned}"; WORLD="${2:-skipped}"
IPA="ZMFEarthLife-V0.1.0.ipa"
echo "# ZMF EarthLife V0.1.0 — ${KIND} build report"
echo
echo "| Item | Value |"
echo "|---|---|"
echo "| Commit | \`${GITHUB_SHA:-local}\` |"
echo "| Ref | ${GITHUB_REF_NAME:-local} |"
echo "| Run | ${GITHUB_RUN_NUMBER:-n/a} |"
echo "| Xcode | $(xcodebuild -version 2>/dev/null | head -1) |"
echo "| Swift | $(swift --version 2>/dev/null | head -1) |"
if [ -f "$IPA" ]; then
  echo "| IPA | \`$IPA\` ($(du -h "$IPA" | cut -f1)) |"
else
  echo "| IPA | not produced |"
fi
APP="Payload/ZMFEarthLife.app"
if [ -d "$APP" ]; then
  echo "| Architectures | $(lipo -archs "$APP/ZMFEarthLife" 2>/dev/null) |"
  echo "| Metal library | $( [ -f "$APP/default.metallib" ] && echo present || echo MISSING ) |"
fi
PACK=$(ls App/Resources/Regions/*.elrp 2>/dev/null | head -1)
if [ -n "$PACK" ]; then
  STATS=$(python3 tools/earthgenesis/earthgenesis.py inspect "$PACK" 2>/dev/null | tr -d '\n' | sed 's/  */ /g')
  echo "| World data | OpenStreetMap region pack bundled: \`$(basename "$PACK")\` |"
  echo "| World stats | \`$STATS\` |"
else
  echo "| World data | **No source-data pack bundled** (download step: ${WORLD}). The app falls back to a clearly labelled procedural placeholder. |"
fi
echo
if [ "$KIND" = "unsigned" ]; then
  echo "> **The unsigned IPA is not directly installable.** iOS only installs apps signed with a valid"
  echo "> certificate and provisioning profile. Re-sign it with your own Apple Developer credentials"
  echo "> (or use the signed workflow path) before installing on an iPhone."
fi
echo
echo "Compilation success does not establish graphical quality or on-device performance;"
echo "see BUILD_STATUS.md for verified vs. unverified items."
