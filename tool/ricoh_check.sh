#!/bin/sh
# Renders a photo with the Ricoh preset through the real iOS pipeline (the PIPELINE block of
# ios/Runner/AppDelegate.swift) on macOS, so the look can be checked without a phone.
# Usage: tool/ricoh_check.sh <photo.jpg> <out.jpg> [maxSide=1600]
# Writes <out>.jpg plus <out>_person.jpg and <out>_skin.jpg (the detected masks).
# ARGS_JSON=<file> renders another look instead of Ricoh (same JSON as tool/ricoh_args.dart).
set -e
cd "$(dirname "$0")/.."
tmp=$(mktemp -d)
if [ -n "$ARGS_JSON" ]; then cp "$ARGS_JSON" "$tmp/args.json"; else
  dart run tool/ricoh_args.dart 2>/dev/null | tail -n 1 | sed "s/^[^{]*//" > "$tmp/args.json"
fi
cp "$tmp/args.json" "${2%.jpg}_args.json" # the exact look rendered, for inspection
{
  printf 'import CoreImage\nimport CoreML\nimport Foundation\nimport ImageIO\nimport Vision\n'
  sed -n '/MARK: - BEGIN PIPELINE/,/MARK: - END PIPELINE/p' ios/Runner/AppDelegate.swift
  cat tool/ricoh_check_main.swift
} > "$tmp/check.swift"
swift "$tmp/check.swift" "$1" "$tmp/args.json" "$2" "${3:-1600}"
