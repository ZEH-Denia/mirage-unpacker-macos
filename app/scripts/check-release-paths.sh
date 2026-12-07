#!/bin/bash
# 直接检查 Mach-O 字节，避免在日志中打印命中的私人路径。
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd -P)"
if LC_ALL=C grep -aF -e '/Users/' -e "$ROOT/" "$1" >/dev/null; then
  echo "发布检查失败：PKD 主程序包含用户目录或构建目录路径。" >&2
  exit 1
else
  status=$?
  # grep 仅在退出码为 1 时表示未命中，读取失败也必须阻止发布。
  [ "$status" -eq 1 ] || exit "$status"
fi
