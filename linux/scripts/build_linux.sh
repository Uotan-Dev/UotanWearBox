#!/bin/sh
# 构建 Linux 发布版并打包为 AppImage：dist/UotanWearBox-<版本>-<架构>.AppImage
#
# 用法（在 Linux / WSL 中执行）：
#   linux/scripts/build_linux.sh
#
# 依赖：Linux 版 Flutter、clang、cmake、ninja、libgtk-3-dev、appimagetool
#       （可用环境变量 APPIMAGETOOL 指定路径）。
# x86_64 版随包附带 Google 官方 adb / fastboot；Google 不提供其他架构的版本，
# 其他架构使用系统中安装的 adb（如 apt install adb）。
# GitHub Actions 中 x86_64 / aarch64 由 .github/workflows/linux.yml 构建。
#
# 龙芯 loongarch64 / RISC-V riscv64：
# - Flutter 官方未发布这两种架构的引擎，需使用社区构建：
#   loongarch64：Flutter-Dart-loong64/flutter-loong64-releases，先执行 flutter config --enable-loong64；
#   riscv64：fivif/flutter-riscv64-linux，先执行 flutter config --enable-riscv64。
# - AppImage 官方没有这两种架构的 runtime / appimagetool，需用 APPIMAGE_RUNTIME
#   指定自行编译的 runtime-<架构>（见 .github/workflows/loongarch64.yml、riscv64.yml）。
# - 构建与打包可分开执行（GitHub Actions 中 Flutter 构建在 QEMU 模拟的容器中进行，
#   appimagetool 在 x86_64 主机上运行）：
#     TARGET_ARCH=loongarch64 BUILD_ONLY=1   linux/scripts/build_linux.sh   # 只构建
#     TARGET_ARCH=loongarch64 PACKAGE_ONLY=1 linux/scripts/build_linux.sh   # 只打包
set -e

ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
cd "$ROOT"

APP_ID="com.gnayoah.wearbox"
ICON_SRC="$ROOT/macos/Runner/Assets.xcassets/AppIcon.appiconset"
DESKTOP_SRC="$ROOT/linux/packaging/$APP_ID.desktop"
APPIMAGETOOL="${APPIMAGETOOL:-appimagetool}"
VERSION="$(sed -n 's/^version: *\([^+]*\).*/\1/p' pubspec.yaml)"

ARCH="${TARGET_ARCH:-$(uname -m)}"
case "$ARCH" in
  x86_64) FLUTTER_ARCH=x64 ;;
  aarch64) FLUTTER_ARCH=arm64 ;;
  loongarch64) FLUTTER_ARCH=loong64 ;;
  riscv64) FLUTTER_ARCH=riscv64 ;;
  *) echo "unsupported arch: $ARCH" >&2; exit 1 ;;
esac

if [ -z "$PACKAGE_ONLY" ]; then
  flutter pub get
  flutter build linux --release --target-platform "linux-$FLUTTER_ARCH"
fi
[ -n "$BUILD_ONLY" ] && exit 0

command -v "$APPIMAGETOOL" >/dev/null 2>&1 || {
  echo "error: 未找到 appimagetool（https://github.com/AppImage/appimagetool/releases）" >&2
  exit 1
}

# appimagetool 只认识 x86_64 / i686 / aarch64 / armhf，ARCH 仅用于选择 runtime 与命名；
# loongarch64 / riscv64 用 --runtime-file 指定 runtime，ARCH 随便给一个已知值让它通过检查，
# 输出文件名由下方 OUT 显式指定，不受影响。
TOOL_ARCH="$ARCH"
set --
if [ "$FLUTTER_ARCH" = "loong64" ] || [ "$FLUTTER_ARCH" = "riscv64" ]; then
  [ -f "$APPIMAGE_RUNTIME" ] || {
    echo "error: $ARCH 需用 APPIMAGE_RUNTIME 指定 runtime-$ARCH" >&2
    exit 1
  }
  TOOL_ARCH=x86_64
  set -- --runtime-file "$APPIMAGE_RUNTIME"
fi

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
ARCH="$TOOL_ARCH" APPIMAGE_EXTRACT_AND_RUN=1 "$APPIMAGETOOL" --no-appstream "$@" "$APPDIR" "$OUT" >/dev/null
echo "Created $OUT"
