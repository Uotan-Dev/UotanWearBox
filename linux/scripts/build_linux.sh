#!/bin/sh
# 构建 Linux 发布版并打包为 AppImage：dist/UotanWearBox-<版本>-<架构>.AppImage
#
# 用法（在 Linux / WSL 中执行）：
#   linux/scripts/build_linux.sh
#
# 依赖：Linux 版 Flutter、clang、cmake、ninja、libgtk-3-dev、appimagetool
#       （可用环境变量 APPIMAGETOOL 指定路径）。
# x86_64 版随包附带 Google 官方 adb / fastboot；Google 不提供 arm64 版，
# arm64 版使用系统中安装的 adb（如 apt install adb）。
# GitHub Actions 中由 .github/workflows/linux.yml 分别在 x64 / arm64 机器上调用。
set -e

ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
cd "$ROOT"

APP_ID="com.gnayoah.wearbox"
ICON_SRC="$ROOT/macos/Runner/Assets.xcassets/AppIcon.appiconset"
DESKTOP_SRC="$ROOT/linux/packaging/$APP_ID.desktop"
APPIMAGETOOL="${APPIMAGETOOL:-appimagetool}"
VERSION="$(sed -n 's/^version: *\([^+]*\).*/\1/p' pubspec.yaml)"

ARCH="$(uname -m)"
case "$ARCH" in
  x86_64) FLUTTER_ARCH=x64 ;;
  aarch64) FLUTTER_ARCH=arm64 ;;
  *) echo "unsupported arch: $ARCH" >&2; exit 1 ;;
esac

command -v "$APPIMAGETOOL" >/dev/null 2>&1 || {
  echo "error: 未找到 appimagetool（https://github.com/AppImage/appimagetool/releases）" >&2
  exit 1
}

flutter pub get
flutter build linux --release

STAGE="$(mktemp -d)"
trap 'rm -rf "$STAGE"' EXIT

APPDIR="$STAGE/UotanWearBox.AppDir"
cp -a "build/linux/$FLUTTER_ARCH/release/bundle" "$APPDIR"
rm -f "$APPDIR/$APP_ID.desktop"
if [ "$FLUTTER_ARCH" = "x64" ]; then
  sh "$ROOT/linux/scripts/bundle_platform_tools.sh" "$APPDIR"
else
  echo "note: Google 未提供 $ARCH 版 platform-tools，包内不含 adb，将使用系统中的 adb" >&2
fi

cp "$DESKTOP_SRC" "$APPDIR/$APP_ID.desktop"
cp "$ICON_SRC/app_icon_512.png" "$APPDIR/$APP_ID.png"
ln -s "$APP_ID.png" "$APPDIR/.DirIcon"
cat > "$APPDIR/AppRun" <<'EOF'
#!/bin/sh
HERE="$(dirname "$(readlink -f "$0")")"
exec "$HERE/watch_assistant" "$@"
EOF
chmod +x "$APPDIR/AppRun"

mkdir -p dist
OUT="dist/UotanWearBox-$VERSION-$ARCH.AppImage"
# WSL / 容器内可能没有 FUSE，用解包方式运行 appimagetool 自身
ARCH="$ARCH" APPIMAGE_EXTRACT_AND_RUN=1 "$APPIMAGETOOL" --no-appstream "$APPDIR" "$OUT" >/dev/null
echo "Created $OUT"
