#!/bin/bash
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
DEBUG="$ROOT/app/.build/debug"
test -x "$ROOT/tools/bin/repkg" || { echo "请先构建 RePKG"; exit 2; }
[[ -f "$DEBUG/libPKDKit.a" || -d "$DEBUG/PKDKit.build" ]] || (cd "$ROOT/app" && swift build -j 2 --disable-sandbox)
OUT="$(mktemp -d "$ROOT/app/.build/native-qa.XXXXXX")"
trap 'rm -r "$OUT"' EXIT
LINK=("$DEBUG/libPKDKit.a")
if [[ ! -f "${LINK[0]}" ]]; then LINK=("$DEBUG/PKDKit.build/"*.swift.o); fi
SWIFT=()
while IFS= read -r file; do SWIFT+=("$file"); done < <(find "$ROOT/app/Sources/PKDApp" -name '*.swift' ! -name PKDApp.swift ! -name UpdateManager.swift)
swiftc -swift-version 5 -j 2 -whole-module-optimization -Onone -D PKD_OFFSCREEN_TEST -parse-as-library \
  -I "$DEBUG" -I "$DEBUG/Modules" "${LINK[@]}" "${SWIFT[@]}" "$ROOT/tools/dev/native-ui-tests.swift" -o "$OUT/PKDTests"
mkdir -p "$OUT/profile/tmp"
python3 -B "$ROOT/tools/testdata/make_shared_texture_scene.py" "$OUT/sample" --bank >/dev/null
touch "$OUT/profile/.pkd-test"
TMPDIR="$OUT/profile/tmp/" HOME="$OUT/profile" CFFIXED_USER_HOME="$OUT/profile" PKD_REPKG_PATH="$ROOT/tools/bin/repkg" \
  "$OUT/PKDTests" "$OUT/profile" "$OUT/sample/scene.pkg"
