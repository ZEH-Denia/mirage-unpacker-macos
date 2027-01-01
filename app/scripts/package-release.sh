#!/bin/bash
# 打包 Release DMG（PKD.app + /Applications 快捷方式）
# 命名约定：Mirage-Unpacker-for-macOS-<版本>.dmg
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
APP="$ROOT/dist/PKD.app"

if [ ! -d "$APP" ]; then
  echo "缺少 $APP，请先运行 ./scripts/make-app.sh" >&2
  exit 1
fi

VERSION="${1:-$(/usr/libexec/PlistBuddy -c "Print :CFBundleShortVersionString" "$APP/Contents/Info.plist")}"
BUILD="${PKD_BUILD:-$VERSION}"
bash "$ROOT/scripts/check-bundle.sh" "$APP" "$VERSION" "$BUILD"
OUT="$ROOT/dist/Mirage-Unpacker-for-macOS-$VERSION.dmg"
STAGING="$(mktemp -d "${TMPDIR:-/tmp}/pkd-release-dmg.XXXXXX")"
CANDIDATE=""
trap 'rm -rf "$STAGING"; if [ -n "$CANDIDATE" ]; then rm -rf "$CANDIDATE"; fi' EXIT
CANDIDATE="$(mktemp -d "$ROOT/dist/.release.XXXXXX")"
NAME="$(basename "$OUT")"

# 以 ditto 保留 app bundle 的资源分支、扩展属性和框架符号链接。
ditto "$APP" "$STAGING/PKD.app"
bash "$ROOT/scripts/check-bundle.sh" "$STAGING/PKD.app" "$VERSION" "$BUILD"
ln -s /Applications "$STAGING/Applications"

# 压缩只读磁盘映像可直接挂载安装；Sparkle 也可使用同一个 DMG 更新。
if [[ "$(sw_vers -productVersion | cut -d. -f1)" -ge 27 ]]; then
  diskutil image create from --volumeName "Mirage Unpacker $VERSION" --format UDZO "$STAGING" "$CANDIDATE/$NAME"
else
  hdiutil create -volname "Mirage Unpacker $VERSION" -format UDZO -srcfolder "$STAGING" "$CANDIDATE/$NAME"
fi
if [[ -n "${PKD_NOTARY_PROFILE:-}" ]]; then
  [[ -n "${PKD_SIGN_IDENTITY:-}" && "${PKD_SIGN_IDENTITY:-}" != - ]] || { echo "公证需要 Developer ID 签名"; exit 1; }
  codesign -dv --verbose=4 "$STAGING/PKD.app" 2>&1 | grep '^Authority=Developer ID Application:' >/dev/null
  codesign --timestamp --sign "$PKD_SIGN_IDENTITY" "$CANDIDATE/$NAME"
  xcrun notarytool submit "$CANDIDATE/$NAME" --keychain-profile "$PKD_NOTARY_PROFILE" --wait
  xcrun stapler staple "$CANDIDATE/$NAME"
  xcrun stapler validate "$CANDIDATE/$NAME"
fi

# 先检查最终映像，失败时不替换上一次通过检查的产物。
(cd "$CANDIDATE" && shasum -a 256 "$NAME" > "$NAME.sha256")
python3 "$ROOT/../scripts/privacy/guard.py" dmg "$CANDIDATE/$NAME" \
  --sha256-file "$CANDIDATE/$NAME.sha256"
mv -f "$CANDIDATE/$NAME" "$OUT"
mv -f "$CANDIDATE/$NAME.sha256" "$OUT.sha256"

echo "产物: $OUT"
ls -lh "$OUT" | awk '{print "大小: " $5}'
echo -n "SHA256: "
awk '{print $1}' "$OUT.sha256"
