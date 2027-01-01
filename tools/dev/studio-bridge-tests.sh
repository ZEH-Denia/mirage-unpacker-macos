#!/bin/bash
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
DEBUG="$ROOT/app/.build/debug"
INDEX="${1:-$ROOT/app/dist/PKD.app/Contents/Resources/ReferencePreview/index.html}"
test -f "$INDEX" && test -x "$ROOT/tools/bin/repkg" || { echo "先构建 RePKG 和 WebUI"; exit 2; }
OUT="$(mktemp -d "$ROOT/app/.build/bridge-qa.XXXXXX")"
trap 'rm -r "$OUT"' EXIT
LINK=("$DEBUG/libPKDKit.a")
if [[ ! -f "${LINK[0]}" ]]; then LINK=("$DEBUG/PKDKit.build/"*.swift.o); fi
SWIFT=()
while IFS= read -r file; do SWIFT+=("$file"); done < <(find "$ROOT/app/Sources/PKDApp" -name '*.swift' ! -name PKDApp.swift ! -name UpdateManager.swift)
swiftc -swift-version 5 -j 2 -whole-module-optimization -Onone -D PKD_OFFSCREEN_TEST -parse-as-library \
  -I "$DEBUG" -I "$DEBUG/Modules" "${LINK[@]}" "${SWIFT[@]}" "$ROOT/tools/dev/studio-bridge-tests.swift" -o "$OUT/PKDTests"
mkdir -p "$OUT/profile"
python3 -B "$ROOT/tools/testdata/make_shared_texture_scene.py" "$OUT/sample" >/dev/null
touch "$OUT/profile/.pkd-test"
HOME="$OUT/profile" CFFIXED_USER_HOME="$OUT/profile" PKD_REPKG_PATH="$ROOT/tools/bin/repkg" \
  "$OUT/PKDTests" "$OUT/profile" "$INDEX" "$OUT/sample/scene.pkg"
