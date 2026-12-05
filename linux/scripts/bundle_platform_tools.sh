#!/bin/sh
# 下载 Google 官方 Linux platform-tools 到 linux/platform-tools（已存在则跳过），
# 由 build_linux.sh 复制进 bundle/platform-tools（lib/platform_tools.dart 会优先使用这里的版本）。
#
# 用法：
#   linux/scripts/bundle_platform_tools.sh            仅下载到缓存目录
#   linux/scripts/bundle_platform_tools.sh <目标目录>  下载并复制到 <目标目录>/platform-tools
set -e

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
CACHE_DIR="$SCRIPT_DIR/../platform-tools"
URL="https://dl.google.com/android/repository/platform-tools-latest-linux.zip"
FILES="adb fastboot NOTICE.txt source.properties"

if [ ! -x "$CACHE_DIR/adb" ] || [ ! -x "$CACHE_DIR/fastboot" ]; then
  echo "Downloading Android platform-tools from $URL"
  TMP_DIR="$(mktemp -d)"
  trap 'rm -rf "$TMP_DIR"' EXIT
  curl -fsSL -o "$TMP_DIR/platform-tools.zip" "$URL"
  unzip -q "$TMP_DIR/platform-tools.zip" -d "$TMP_DIR"
  mkdir -p "$CACHE_DIR"
  for f in $FILES; do
    cp "$TMP_DIR/platform-tools/$f" "$CACHE_DIR/$f"
  done
  chmod +x "$CACHE_DIR/adb" "$CACHE_DIR/fastboot"
fi

if [ -n "$1" ]; then
  DEST="$1/platform-tools"
  mkdir -p "$DEST"
  for f in $FILES; do
    cp -p "$CACHE_DIR/$f" "$DEST/$f"
  done
  echo "Bundled platform-tools into $DEST"
fi
