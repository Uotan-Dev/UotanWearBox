#!/bin/sh
# Xcode 构建阶段「Strip resource bundle signatures」（仅 Release）。
#
# 插件（Swift Package）的资源包只含隐私清单等资源、没有可执行文件，但构建时被单独签了开发证书；
# 导出时 Xcode 不会为 Resources 下的资源包重签发布证书，导致 App Store 报 ITMS-90284。
# 去掉其独立签名，作为普通资源由 App 的签名统一封装。
set -e

if [ "$CONFIGURATION" != "Release" ] || [ -z "$TARGET_BUILD_DIR" ] || [ -z "$UNLOCALIZED_RESOURCES_FOLDER_PATH" ]; then
  exit 0
fi

RESOURCES="$TARGET_BUILD_DIR/$UNLOCALIZED_RESOURCES_FOLDER_PATH"

# 旧版本曾把 Google 的 adb / fastboot 打包进 Resources/platform-tools（引用非公开 API，App Store 拒收）；
# 增量构建时 Xcode 不会删除这些残留文件，这里确保它们不会进入安装包
if [ -e "$RESOURCES/platform-tools" ]; then
  rm -rf "$RESOURCES/platform-tools"
  echo "Removed stale platform-tools from an earlier build"
fi
for bundle in "$RESOURCES"/*.bundle; do
  [ -d "$bundle" ] || continue
  if [ -e "$bundle/Contents/MacOS" ]; then
    echo "warning: $bundle contains an executable; keeping its signature" >&2
    continue
  fi
  codesign --remove-signature "$bundle" 2>/dev/null || true
  rm -rf "$bundle/Contents/_CodeSignature"
  echo "Removed standalone signature from ${bundle##*/}"
done
