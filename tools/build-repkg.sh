#!/usr/bin/env bash
# 构建 RePKG（macOS / Linux 版）
#
# 用法: ./build-repkg.sh [运行时标识符]     默认按本机架构选择 osx-arm64 或 osx-x64
#
# 上游 notscuffed/repkg 只面向 Windows（net472）。本脚本会：
#   1. 首次运行时 clone 上游到 tools/repkg
#   2. 应用 macOS 兼容性、原子写入、静态帧及流式动画补丁
#   3. 以 self-contained 单文件方式发布到 tools/bin/repkg
set -euo pipefail

case "$(uname -m)" in
  x86_64) RID="${1:-osx-x64}" ;;
  *) RID="${1:-osx-arm64}" ;;
esac
TOOLS_DIR="$(cd "$(dirname "$0")" && pwd)"
SRC_DIR="$TOOLS_DIR/repkg"
OUT_DIR="$TOOLS_DIR/bin"
UPSTREAM="${REPKG_UPSTREAM:-https://github.com/notscuffed/repkg.git}"

# --- 1. 取源码 -------------------------------------------------------------
REPKG_REVISION=8005eb271f4cb5b9e375bafa912029a0d67b5eb8
if [ ! -d "$SRC_DIR" ]; then
  echo "==> 未找到上游源码，正在 clone $UPSTREAM"
  git clone --no-checkout --no-tags "$UPSTREAM" "$SRC_DIR"
  git -C "$SRC_DIR" checkout --detach "$REPKG_REVISION"
fi
# 不在已有工作树中自动切换分支或清理改动。
if [ ! -e "$SRC_DIR/.git" ] || [ "$(git -C "$SRC_DIR" rev-parse HEAD)" != "$REPKG_REVISION" ]; then
  echo "!! 需要 RePKG $REPKG_REVISION。请先保留本地改动并准备对应版本的 tools/repkg。" >&2
  exit 1
fi

for patch_file in "$TOOLS_DIR/repkg-macos.patch" "$TOOLS_DIR/repkg-atomic-output.patch" "$TOOLS_DIR/repkg-static-frame.patch" "$TOOLS_DIR/repkg-performance.patch"; do
  if [ ! -f "$patch_file" ]; then
    echo "!! 缺少补丁：$patch_file" >&2
    exit 1
  elif git -C "$SRC_DIR" apply --ignore-space-change --check "$patch_file" 2>/dev/null; then
    echo "==> 应用 $(basename "$patch_file")"
    git -C "$SRC_DIR" apply --ignore-space-change "$patch_file"
  elif git -C "$SRC_DIR" apply --ignore-space-change --check --reverse "$patch_file" 2>/dev/null; then
    echo "==> 已应用 $(basename "$patch_file")"
  else
    echo "!! 补丁无法应用（上游可能已更新）。检查 $patch_file 后再构建。" >&2
    exit 1
  fi
done

# --- 2. 定位 .NET SDK -----------------------------------------------------
DOTNET="${DOTNET:-}"
if [ -z "$DOTNET" ]; then
  for candidate in "$HOME/.dotnet/dotnet" /opt/homebrew/bin/dotnet /usr/local/share/dotnet/dotnet; do
    if [ -x "$candidate" ]; then DOTNET="$candidate"; break; fi
  done
fi
if [ -z "$DOTNET" ]; then
  DOTNET="$(command -v dotnet || true)"
fi
if [ -z "$DOTNET" ]; then
  cat >&2 <<'EOF'
未找到 dotnet。请先安装 .NET 8 SDK（二选一）：

  1) Homebrew（需要管理员密码）
     brew install --cask dotnet-sdk

  2) 官方脚本装到用户目录（无需 sudo）
     curl -fsSL https://dot.net/v1/dotnet-install.sh -o /tmp/dotnet-install.sh
     bash /tmp/dotnet-install.sh --channel 8.0 --install-dir "$HOME/.dotnet"

装好后重新运行本脚本即可。
EOF
  exit 1
fi

echo "==> dotnet: $DOTNET ($("$DOTNET" --version))"
echo "==> RID:    $RID"

# --- 3. 发布 --------------------------------------------------------------
"$DOTNET" publish "$SRC_DIR/RePKG/RePKG.csproj" \
  -c Release \
  -r "$RID" \
  --self-contained true \
  -p:PublishSingleFile=true \
  -p:PublishTrimmed=true \
  -p:EnableCompressionInSingleFile=true \
  -o "$OUT_DIR"

chmod +x "$OUT_DIR/repkg"
if [ ! -f "$SRC_DIR/THIRD-PARTY-NOTICES.txt" ]; then
  echo "!! 上游缺少 THIRD-PARTY-NOTICES.txt，无法生成完整发布许可声明。" >&2
  exit 1
fi
cp "$SRC_DIR/THIRD-PARTY-NOTICES.txt" "$OUT_DIR/REPKG-THIRD-PARTY-NOTICES.txt"
echo
echo "==> 构建完成: $OUT_DIR/repkg"
"$OUT_DIR/repkg" version

# --- 4. 冒烟测试 ----------------------------------------------------------
# 单文件发布必须把 ImageSharp / LZ4 等运行时依赖打进去，否则解包时会在
# TEX → PNG 这一步抛 FileNotFoundException。这里直接跑一次真实转换来验证。
TEST_PKG="$TOOLS_DIR/testdata/test_scene.pkg"
SMOKE_DIR="$(mktemp -d)"
trap 'rm -r "$SMOKE_DIR"' EXIT
if [ ! -f "$TEST_PKG" ]; then
  python3 "$TOOLS_DIR/testdata/make_test_pkg.py" "$SMOKE_DIR"
  TEST_PKG="$SMOKE_DIR/test_scene.pkg"
fi
if ! "$OUT_DIR/repkg" extract -o "$SMOKE_DIR/out" "$TEST_PKG" >"$SMOKE_DIR/log.txt" 2>&1 ||
   ! grep -qx 'Done' "$SMOKE_DIR/log.txt" ||
   grep -qiE 'exception|failed to write texture|could not load' "$SMOKE_DIR/log.txt"; then
  echo "!! 冒烟失败：RePKG 解包异常" >&2
  tail -10 "$SMOKE_DIR/log.txt" >&2
  exit 1
fi
python3 -B - "$TOOLS_DIR/testdata" "$SMOKE_DIR/out" <<'CHECK_PNG'
import sys
from pathlib import Path
sys.path.insert(0, sys.argv[1])
from verify_png import decode

for name, size in (("test_quad", 64), ("test_dxt5", 16)):
    w, h, channels, pixels = decode(Path(sys.argv[2]) / "materials" / (name + ".png"))
    if (w, h) != (size, size) or channels not in (3, 4):
        raise SystemExit(f"{name} 尺寸或通道错误：{w}x{h} ({channels})")
    colors = ((255, 0, 0), (0, 255, 0), (0, 0, 255), (255, 255, 0))
    for y in range(h):
        for x in range(w):
            index = 0 if name == "test_dxt5" else (y >= size // 2) * 2 + (x >= size // 2)
            start = (y * w + x) * channels
            if tuple(pixels[start:start + channels]) != (colors[index] + (255,))[:channels]:
                raise SystemExit(f"{name} 像素错误：({x}, {y})")
CHECK_PNG
echo "==> 冒烟通过：两张 PNG 的尺寸与像素均已核对"
