#!/bin/bash
# 组装 PKD.app（本机无 Xcode，故用 SwiftPM 编译 + 手工建 bundle）
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"      # app/
REPO="$(dirname "$ROOT")"                      # 仓库根
APP="$ROOT/dist/PKD.app"
mkdir -p "$ROOT/dist"
# 先让旧构建凭据失效，保留上一个通过验证的安装包。
: > "$ROOT/dist/.pkd-receipt"
TAG_VERSION="$(git -C "$REPO" describe --tags --exact-match HEAD 2>/dev/null || true)"
TAG_VERSION="${TAG_VERSION#v}"
VERSION="${PKD_VERSION:-${TAG_VERSION:-$(tr -d '\n' < "$REPO/VERSION")}}"
BUILD="${PKD_BUILD:-$VERSION}"

if ! [[ "$VERSION" =~ ^[0-9]+(\.[0-9]+){1,2}$ ]]; then echo "版本不正确" >&2; exit 1; fi
if ! [[ "$BUILD" =~ ^[0-9]+(\.[0-9]+){0,2}$ ]]; then
  echo "CFBundleVersion 必须是 1 到 3 段的数字版本，当前值：$BUILD" >&2
  exit 1
fi

echo "==> 编译 release"
cd "$ROOT"
# Give both Swift and its Clang link driver the active SDK. Otherwise some
# SwiftPM versions stamp the deployment target as the SDK and AppKit switches
# the title bar to its legacy layout, offset from the actual sidebar divider.
SDK="$(xcrun --sdk macosx --show-sdk-path)"
swift build -c release --disable-sandbox --product PKD --sdk "$SDK" \
  -Xswiftc -Xclang-linker -Xswiftc "-isysroot$SDK"

if [ ! -x "$REPO/tools/bin/repkg" ]; then
  echo "缺少解包引擎 $REPO/tools/bin/repkg" >&2
  echo "请先运行: ./tools/build-repkg.sh" >&2
  exit 1
fi
if [ ! -f "$REPO/tools/bin/REPKG-THIRD-PARTY-NOTICES.txt" ]; then
  echo "缺少 RePKG 第三方许可证声明，请重新运行 ./tools/build-repkg.sh" >&2
  exit 1
fi

SPARKLE_ARTIFACT="$ROOT/.build/artifacts/Sparkle/Sparkle"
SPARKLE_FRAMEWORK="$(find "$SPARKLE_ARTIFACT/Sparkle.xcframework" -path '*/Sparkle.framework' -type d -print -quit 2>/dev/null || true)"
if [ -z "$SPARKLE_FRAMEWORK" ] || [ ! -d "$SPARKLE_FRAMEWORK" ]; then
  echo "缺少 Sparkle.framework：$SPARKLE_ARTIFACT" >&2
  echo "请先运行 swift package resolve --disable-sandbox" >&2
  exit 1
fi

echo "==> 组装 bundle"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources" "$APP/Contents/Frameworks"

cp "$ROOT/.build/release/PKD" "$APP/Contents/MacOS/PKD"
chmod +x "$APP/Contents/MacOS/PKD"
# 只清理待签名副本的调试映射，保留 SwiftPM 构建产物供本地调试。
xcrun strip -S "$APP/Contents/MacOS/PKD"

# 引擎放在 MacOS/ 而不是 Resources/：便于被 codesign 当作辅助可执行文件一起签名
cp "$REPO/tools/bin/repkg" "$APP/Contents/MacOS/repkg"
chmod 755 "$APP/Contents/MacOS/repkg"

echo "==> 嵌入 Sparkle"
ditto "$SPARKLE_FRAMEWORK" "$APP/Contents/Frameworks/Sparkle.framework"

echo "==> 生成图标"
ICON="$ROOT/dist/icon-1024.png"
swift "$ROOT/scripts/render-app-icon.swift" "$ROOT/Resources/AppIcon.png" "$ICON"
ICONSET="$ROOT/dist/AppIcon.iconset"
rm -rf "$ICONSET"
mkdir -p "$ICONSET"
for size in 16 32 128 256 512; do
  sips -z "$size" "$size" "$ICON" --out "$ICONSET/icon_${size}x${size}.png" >/dev/null
  retina=$((size * 2))
  sips -z "$retina" "$retina" "$ICON" --out "$ICONSET/icon_${size}x${size}@2x.png" >/dev/null
done
iconutil -c icns "$ICONSET" -o "$APP/Contents/Resources/AppIcon.icns"

echo "==> 打包许可证与第三方声明"
cp "$REPO/LICENSE" "$APP/Contents/Resources/LICENSE.txt"
cp "$REPO/THIRD-PARTY-NOTICES.md" "$APP/Contents/Resources/THIRD-PARTY-NOTICES.md"
cp "$REPO/tools/bin/REPKG-THIRD-PARTY-NOTICES.txt" \
  "$APP/Contents/Resources/REPKG-THIRD-PARTY-NOTICES.txt"
cp "$REPO/third-party-licenses/Sparkle-LICENSE.txt" \
  "$APP/Contents/Resources/SPARKLE-LICENSE.txt"

echo "==> 写入 Info.plist"
cp "$ROOT/Resources/Info.plist.template" "$APP/Contents/Info.plist"
plutil -replace CFBundleShortVersionString -string "$VERSION" "$APP/Contents/Info.plist"
plutil -replace CFBundleVersion -string "$BUILD" "$APP/Contents/Info.plist"
plutil -lint "$APP/Contents/Info.plist" >/dev/null
printf 'APPL????' > "$APP/Contents/PkgInfo"

echo "==> 签名（分层，不用 --deep）"
xattr -cr "$APP" || true
SIGN=(--force --sign "${PKD_SIGN_IDENTITY:--}")
ENGINE_FLAGS=()
if [[ -n "${PKD_SIGN_IDENTITY:-}" && "${PKD_SIGN_IDENTITY:-}" != - ]]; then
  SIGN+=(--timestamp --options runtime)
  ENGINE_FLAGS+=(--entitlements "$ROOT/Resources/repkg.entitlements")
fi
codesign "${SIGN[@]}" ${ENGINE_FLAGS[@]+"${ENGINE_FLAGS[@]}"} --identifier com.zeh.pkd.repkg "$APP/Contents/MacOS/repkg"
codesign "${SIGN[@]}" --identifier com.zeh.pkd "$APP/Contents/MacOS/PKD"
codesign "${SIGN[@]}" --identifier com.zeh.pkd "$APP"

echo "==> 验证"
codesign --verify --deep --strict "$APP"
echo "签名校验通过"
otool -L "$APP/Contents/MacOS/PKD" | rg -q 'Sparkle.framework/Versions/.*/Sparkle' || {
  echo "PKD 可执行文件未链接到内嵌的 Sparkle.framework" >&2
  exit 1
}
bash "$ROOT/scripts/check-bundle.sh" "$APP" "$VERSION" "$BUILD" record
echo "✅ 产物：$APP"
du -sh "$APP"
