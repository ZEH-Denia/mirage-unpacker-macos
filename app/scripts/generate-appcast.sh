#!/bin/bash
# 为当前版本生成经过 EdDSA 签名的 Sparkle appcast。
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
REPO="$(dirname "$ROOT")"
if [ "$#" -ge 1 ]; then
  VERSION="$1"
else
  VERSION="$(/usr/libexec/PlistBuddy -c "Print :CFBundleShortVersionString" "$ROOT/dist/PKD.app/Contents/Info.plist")"
fi
TAG="${2:-v$VERSION}"
ARCHIVE="$ROOT/dist/Mirage-Unpacker-for-macOS-$VERSION.dmg"
SPARKLE_TOOL="$ROOT/.build/artifacts/Sparkle/Sparkle/bin/generate_appcast"

if [ ! -x "$SPARKLE_TOOL" ]; then
  echo "缺少 Sparkle generate_appcast，请先运行 swift package resolve --disable-sandbox" >&2
  exit 1
fi
if [ ! -f "$ARCHIVE" ]; then
  echo "缺少发布 DMG：$ARCHIVE，请先运行 ./scripts/package-release.sh" >&2
  exit 1
fi

[[ "$TAG" == "v$VERSION" ]] || { echo "标签与版本不符"; exit 1; }
bash "$ROOT/scripts/check-bundle.sh" "$ROOT/dist/PKD.app" "$VERSION" "${PKD_BUILD:-$VERSION}"
TEMP_DIR="$(mktemp -d)"
STAGED_FEED=""
trap 'rm -rf "$TEMP_DIR"; if [ -n "$STAGED_FEED" ]; then rm -f "$STAGED_FEED"; fi' EXIT
[ -f "$ARCHIVE.sha256" ] || { echo "缺少 DMG 摘要"; exit 1; }
# 只将已核对摘要和内容的副本交给 Sparkle，检查失败时保持现有更新源不变。
cp "$ARCHIVE" "$TEMP_DIR/"
python3 "$REPO/scripts/privacy/guard.py" dmg "$TEMP_DIR/$(basename "$ARCHIVE")" \
  --sha256-file "$ARCHIVE.sha256"

DOWNLOAD_PREFIX="https://github.com/ZEH-Denia/mirage-unpacker-macos/releases/download/$TAG/"
"$SPARKLE_TOOL" --download-url-prefix "$DOWNLOAD_PREFIX" "$TEMP_DIR"

/usr/bin/swift "$ROOT/scripts/verify-appcast.swift" "$ROOT/Resources/Info.plist.template" \
  "$TEMP_DIR/appcast.xml" "$ARCHIVE" "$VERSION" "$DOWNLOAD_PREFIX$(basename "$ARCHIVE")"

mkdir -p "$REPO/updates"
STAGED_FEED="$(mktemp "$REPO/updates/.appcast.XXXXXX")"
install -m 644 "$TEMP_DIR/appcast.xml" "$STAGED_FEED"
mv -f "$STAGED_FEED" "$REPO/updates/appcast.xml"
echo "已生成并签名：$REPO/updates/appcast.xml"
echo "发布 DMG 后，将此文件推送到 main 以部署 GitHub Pages 更新 feed。"
