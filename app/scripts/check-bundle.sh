#!/bin/bash
# Verify the actual signed bundle before packaging. A failed build never leaves a usable receipt.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
APP="${1:?expected app}"
VERSION="${2:?expected version}"
BUILD="${3:?expected build}"
MODE="${4:-verify}"
PLIST="$APP/Contents/Info.plist"
RECEIPT="$ROOT/dist/.pkd-receipt"
fail() { echo "$1" >&2; exit 1; }
[[ "$VERSION" =~ ^[0-9]+(\.[0-9]+){1,2}$ ]] || fail "版本号格式不正确"
[[ "$(plutil -extract CFBundleShortVersionString raw "$PLIST")" == "$VERSION" ]] || fail "应用版本与打包版本不符"
[[ "$(plutil -extract CFBundleVersion raw "$PLIST")" == "$BUILD" ]] || fail "应用构建号不符"
ARCH="${PKD_ARCH:-$(uname -m)}"
for bin in PKD repkg; do
  lipo -verify_arch "$ARCH" "$APP/Contents/MacOS/$bin" || fail "$bin 不支持 $ARCH"
done
codesign --verify --deep --strict "$APP"
bash "$ROOT/scripts/check-release-paths.sh" "$APP/Contents/MacOS/PKD"
fingerprint() {
  printf '%s\n' "$VERSION" "$BUILD" "$ARCH" "$(git -C "$ROOT" rev-parse HEAD 2>/dev/null || echo archive)"
  (cd "$APP/Contents" && shasum -a 256 Info.plist MacOS/{PKD,repkg} _CodeSignature/CodeResources Resources/ReferencePreview/{main.js,styles.css})
}
if [[ "$MODE" == record ]]; then
  fingerprint > "$RECEIPT.new"
  mv "$RECEIPT.new" "$RECEIPT"
else
  [[ -s "$RECEIPT" ]] && fingerprint | cmp -s "$RECEIPT" - || fail "本次构建凭据不匹配，请重新构建后再打包。"
fi
