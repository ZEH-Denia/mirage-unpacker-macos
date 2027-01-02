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
# Xcode 26 lipo treats every argument after -verify_arch as an architecture.
for bin in PKD repkg; do
  lipo "$APP/Contents/MacOS/$bin" -verify_arch "$ARCH" || fail "$bin 不支持 $ARCH"
done
codesign --verify --deep --strict "$APP"
bash "$ROOT/scripts/check-release-paths.sh" "$APP/Contents/MacOS/PKD"
fingerprint() {
  printf '%s\n' "$VERSION" "$BUILD" "$ARCH" "$(git -C "$ROOT" rev-parse HEAD 2>/dev/null || echo archive)"
  (cd "$APP/Contents" && shasum -a 256 Info.plist MacOS/{PKD,repkg} _CodeSignature/CodeResources)
}
if [[ "$MODE" == record ]]; then
  # AppKit picks its toolbar geometry using the SDK recorded by the linker.
  # The active SDK and the deployment target are deliberately separate.
  BUILD_INFO="$(xcrun vtool -show-build "$APP/Contents/MacOS/PKD")"
  LINKED_SDK="$(awk '$1 == "sdk" {print $2; exit}' <<< "$BUILD_INFO")"
  ACTIVE_SDK="$(xcrun --sdk macosx --show-sdk-version)"
  [[ "${LINKED_SDK%%.*}" == "${ACTIVE_SDK%%.*}" ]] || fail "链接 SDK 与当前 SDK 不一致，请检查工具栏构建配置。"
  fingerprint > "$RECEIPT.new"
  mv "$RECEIPT.new" "$RECEIPT"
else
  [[ -s "$RECEIPT" ]] && fingerprint | cmp -s "$RECEIPT" - || fail "本次构建凭据不匹配，请重新构建后再打包。"
fi
