#!/bin/sh
# 构建 Linux 发布版并打包为 dist/UotanWearBox-<版本>-linux-x64.tar.gz。
#
# 用法（在 Linux / WSL 中执行，需要 Linux 版 Flutter、clang、cmake、ninja、libgtk-3-dev）：
#   linux/scripts/build_linux.sh
#
# 包内结构：
#   UotanWearBox/                Flutter bundle（watch_assistant 可执行文件、lib/、data/）
#   UotanWearBox/platform-tools/ Google 官方 adb / fastboot（仅 x64，Google 不提供 arm64 版）
#   UotanWearBox/install.sh      安装到 /opt，注册桌面入口、图标与 ADB 的 udev 规则（需 sudo）
#   UotanWearBox/uninstall.sh
set -e

ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
cd "$ROOT"

APP_ID="com.gnayoah.wearbox"
UDEV_RULE="51-uotan-wearbox-android.rules"
VERSION="$(sed -n 's/^version: *\([^+]*\).*/\1/p' pubspec.yaml)"
ARCH="$(uname -m)"
case "$ARCH" in
  x86_64) FLUTTER_ARCH=x64 ;;
  aarch64) FLUTTER_ARCH=arm64 ;;
  *) echo "unsupported arch: $ARCH" >&2; exit 1 ;;
esac

flutter pub get
flutter build linux --release

BUNDLE="build/linux/$FLUTTER_ARCH/release/bundle"
STAGE="$(mktemp -d)"
trap 'rm -rf "$STAGE"' EXIT
PKG="$STAGE/UotanWearBox"
cp -a "$BUNDLE" "$PKG"

if [ "$FLUTTER_ARCH" = "x64" ]; then
  sh "$ROOT/linux/scripts/bundle_platform_tools.sh" "$PKG"
else
  echo "warning: Google 未提供 $ARCH 版 platform-tools，包内不含 adb，将使用系统中的 adb" >&2
fi

cat > "$PKG/install.sh" <<EOF
#!/bin/sh
# 安装 Uotan WearBox（柚坛手表助手）到 /opt/uotan-wearbox
set -e
[ "\$(id -u)" -eq 0 ] || exec sudo "\$0" "\$@"
SRC="\$(cd "\$(dirname "\$0")" && pwd)"
DEST=/opt/uotan-wearbox
rm -rf "\$DEST"
mkdir -p "\$DEST"
cp -a "\$SRC"/. "\$DEST"/
rm -f "\$DEST/install.sh" "\$DEST/$APP_ID.desktop"
ln -sf "\$DEST/watch_assistant" /usr/local/bin/uotan-wearbox
# 允许当前登录用户直接访问 ADB / fastboot 接口的 USB 设备（否则 adb 显示 no permissions）
install -Dm644 /dev/stdin /etc/udev/rules.d/$UDEV_RULE <<'RULE'
SUBSYSTEM=="usb", ENV{DEVTYPE}=="usb_device", ENV{ID_USB_INTERFACES}=="*:ff420?:*", MODE="0660", TAG+="uaccess"
RULE
udevadm control --reload-rules 2>/dev/null || true
udevadm trigger --subsystem-match=usb 2>/dev/null || true
install -Dm644 "\$SRC/data/app_icon.png" /usr/share/icons/hicolor/512x512/apps/$APP_ID.png
sed "s|^Exec=.*|Exec=\$DEST/watch_assistant|" "\$SRC/$APP_ID.desktop" \\
  > /usr/share/applications/$APP_ID.desktop
gtk-update-icon-cache -q /usr/share/icons/hicolor 2>/dev/null || true
update-desktop-database -q /usr/share/applications 2>/dev/null || true
echo "Uotan WearBox 已安装到 \$DEST"
EOF

cat > "$PKG/uninstall.sh" <<EOF
#!/bin/sh
set -e
[ "\$(id -u)" -eq 0 ] || exec sudo "\$0" "\$@"
rm -rf /opt/uotan-wearbox
rm -f /usr/local/bin/uotan-wearbox \\
  /usr/share/icons/hicolor/512x512/apps/$APP_ID.png \\
  /usr/share/applications/$APP_ID.desktop \\
  /etc/udev/rules.d/$UDEV_RULE
udevadm control --reload-rules 2>/dev/null || true
gtk-update-icon-cache -q /usr/share/icons/hicolor 2>/dev/null || true
update-desktop-database -q /usr/share/applications 2>/dev/null || true
echo "Uotan WearBox 已卸载"
EOF
chmod +x "$PKG/install.sh" "$PKG/uninstall.sh"

mkdir -p dist
OUT="dist/UotanWearBox-$VERSION-linux-$FLUTTER_ARCH.tar.gz"
tar -C "$STAGE" -czf "$OUT" UotanWearBox
echo "$OUT"
