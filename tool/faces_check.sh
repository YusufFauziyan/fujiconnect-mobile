#!/bin/sh
# Groups the faces in a folder of JPEGs with the app's own code (the FACES block of AppDelegate.swift
# and the bundled SFace model) and writes a contact sheet, one row per person, to check People on a Mac.
# Usage: tool/faces_check.sh <folder of .jpg> <sheet.png> [maxSide=1024] [minSimilarity=0.4]
set -e
here=$(cd "$(dirname "$0")" && pwd)
tmp=$(mktemp -d)
{ printf 'import Foundation\nimport CoreGraphics\nimport CoreML\nimport ImageIO\nimport Vision\n'
  sed -n '/MARK: - BEGIN FACES/,/MARK: - END FACES/p' "$here/../ios/Runner/AppDelegate.swift"; } > "$tmp/core.swift"
cp "$here/faces_check_main.swift" "$tmp/main.swift"
swiftc -O "$tmp/core.swift" "$tmp/main.swift" -o "$tmp/faces"
"$tmp/faces" "$1" "$2" "$here/../assets/models/SFace.mlmodelc" "${3:-1024}" "${4:-0.4}"
