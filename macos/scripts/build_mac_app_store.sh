#!/bin/sh
# 构建 macOS 版（Mac App Store 版，App 沙盒）并导出可上传的 .pkg。
#
# macOS 只发布 Mac App Store 版：普通的 flutter build macos 产物与此相同（沙盒、Release.entitlements、
# 不打包 adb / fastboot，ADB 与 fastboot 由 Dart 通过 USB 直接实现，见 lib/usb、lib/adb、lib/fastboot）。
# 本脚本负责用团队证书归档并导出 App Store Connect 所需的 .pkg。
#
# 用法（在仓库根目录）：
#   macos/scripts/build_mac_app_store.sh            归档并导出 build/macos/mas/export/*.pkg
#   macos/scripts/build_mac_app_store.sh --archive  只归档（用于本地检查）
set -e

ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
FLUTTER="${FLUTTER:-$HOME/fvm/versions/3.47.8/bin/flutter}"
TEAM_ID="P4444UX6NR"
OUT="$ROOT/build/macos/mas"
ARCHIVE="$OUT/WearBox.xcarchive"

cd "$ROOT"
# 生成 Flutter 构建配置（Flutter/ephemeral/Flutter-Generated.xcconfig）
"$FLUTTER" build macos --release --config-only

rm -rf "$ARCHIVE"
xcodebuild \
  -workspace macos/Runner.xcworkspace \
  -scheme Runner \
  -configuration Release \
  -archivePath "$ARCHIVE" \
  -allowProvisioningUpdates \
  DEVELOPMENT_TEAM="$TEAM_ID" \
  CODE_SIGN_IDENTITY="Apple Development" \
  archive

if [ "$1" = "--archive" ]; then
  echo "Archived to $ARCHIVE"
  exit 0
fi

cat > "$OUT/ExportOptions.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>method</key>
  <string>app-store-connect</string>
  <key>teamID</key>
  <string>$TEAM_ID</string>
  <key>signingStyle</key>
  <string>automatic</string>
  <key>destination</key>
  <string>export</string>
</dict>
</plist>
PLIST

rm -rf "$OUT/export"
xcodebuild -exportArchive \
  -archivePath "$ARCHIVE" \
  -exportOptionsPlist "$OUT/ExportOptions.plist" \
  -exportPath "$OUT/export" \
  -allowProvisioningUpdates
echo "Exported to $OUT/export"
