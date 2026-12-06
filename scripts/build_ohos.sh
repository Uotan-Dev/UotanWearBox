#!/bin/sh
# 构建鸿蒙（HarmonyOS NEXT）未签名 HAP：dist/UotanWearBox-<版本>-harmonyos-unsigned.hap
#
# 用法（在 Linux 中执行，GitHub Actions 见 .github/workflows/harmonyos.yml）：
#   scripts/build_ohos.sh
#
# 依赖：
# - Flutter 鸿蒙社区版（CPF-Flutter/flutter_flutter，标签 3.44.9+ohos-1.0.0）在 PATH 中
# - 华为 Command Line Tools 26.0.0（DEVECO_SDK_HOME 指向其中的 sdk 目录，hvigorw / ohpm 在 PATH 中）
# - JDK 17
#
# 鸿蒙工程（ohos/）与鸿蒙插件依赖只在构建时生成 / 添加，不提交到仓库，
# 以免影响其他平台的构建。HAP 不签名，用户需自行签名后安装。
set -e

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"

APP_ID="com.gnayoah.wearbox"
ICON="$ROOT/macos/Runner/Assets.xcassets/AppIcon.appiconset/app_icon_512.png"
VERSION="$(sed -n 's/^version: *\([^+]*\).*/\1/p' pubspec.yaml)"
BUILD_NUMBER="$(sed -n 's/^version: *[^+]*+\([0-9]*\).*/\1/p' pubspec.yaml)"
# 鸿蒙插件（openharmony-tpc/flutter_packages 中与 Flutter 3.44.9 对应的分支）
TPC_PACKAGES="https://gitcode.com/openharmony-tpc/flutter_packages.git"
TPC_REF="oh-3.44.9-release"

# 1. 生成鸿蒙工程
if [ ! -d ohos ]; then
  flutter create --platforms ohos --org com.gnayoah .
fi

# 2. 添加有鸿蒙实现的插件（shared_preferences / path_provider / url_launcher 为联合插件的鸿蒙实现；
#    file_picker 8.x 没有鸿蒙实现，用 file_picker_ohos 提供原生端，Dart 端见 lib/main.dart）
flutter pub add \
  "shared_preferences_ohos:{\"git\":{\"url\":\"$TPC_PACKAGES\",\"ref\":\"$TPC_REF\",\"path\":\"packages/shared_preferences/shared_preferences_ohos\"}}" \
  "path_provider_ohos:{\"git\":{\"url\":\"$TPC_PACKAGES\",\"ref\":\"master\",\"path\":\"packages/path_provider/path_provider_ohos\"}}" \
  "url_launcher_ohos:{\"git\":{\"url\":\"$TPC_PACKAGES\",\"ref\":\"$TPC_REF\",\"path\":\"packages/url_launcher/url_launcher_ohos\"}}" \
  "file_picker_ohos:{\"git\":{\"url\":\"https://gitcode.com/CPF-Flutter/fluttertpc_file_picker.git\",\"ref\":\"10.3.8-ohos-1.0.0\"}}"

# 3. 应用信息：包名、版本、名称、图标、设备类型、编译 SDK
python3 - "$APP_ID" "$VERSION" "$BUILD_NUMBER" <<'EOF'
import json, pathlib, re, sys
app_id, version, build = sys.argv[1], sys.argv[2], sys.argv[3] or "1"

def sub(path, pattern, repl, count=1):
    p = pathlib.Path(path)
    s, n = re.subn(pattern, repl, p.read_text(encoding="utf-8"), count=count)
    if n == 0:
        sys.exit(f"{path}: 未找到 {pattern}")
    p.write_text(s, encoding="utf-8")

sub("ohos/AppScope/app.json5", r'"bundleName":\s*"[^"]*"', f'"bundleName": "{app_id}"')
sub("ohos/AppScope/app.json5", r'"vendor":\s*"[^"]*"', '"vendor": "gnayoah"')
sub("ohos/AppScope/app.json5", r'"versionCode":\s*\d+', f'"versionCode": {int(build)}')
sub("ohos/AppScope/app.json5", r'"versionName":\s*"[^"]*"', f'"versionName": "{version}"')
# 应用必须以 SDK 26.0.0 编译（见 Flutter 3.44.9+ohos-1.0.0 ReleaseNote），可运行于 5.0.5(17) 及以上
s = pathlib.Path("ohos/build-profile.json5").read_text(encoding="utf-8")
if "compileSdkVersion" not in s:
    sub("ohos/build-profile.json5", r'("compatibleSdkVersion":\s*"[^"]*",)',
        r'\1\n        "compileSdkVersion": "26.0.0",')
# 手机、平板、电脑（2in1）
sub("ohos/entry/src/main/module.json5", r'"deviceTypes":\s*\[[^\]]*\]',
    '"deviceTypes": ["phone", "tablet", "2in1"]')

# 应用名（AppScope 的 app_name）与桌面图标名（entry 的 EntryAbility_label），中文系统显示中文名
names = {"base": "Uotan WearBox", "en_US": "Uotan WearBox", "zh_CN": "柚坛手表助手"}
for res, key in (("ohos/AppScope/resources", "app_name"),
                 ("ohos/entry/src/main/resources", "EntryAbility_label")):
    for lang, label in names.items():
        p = pathlib.Path(res, lang, "element", "string.json")
        data = json.loads(p.read_text(encoding="utf-8")) if p.exists() else {"string": []}
        items = [x for x in data["string"] if x["name"] == key]
        if items:
            items[0]["value"] = label
        else:
            data["string"].append({"name": key, "value": label})
        p.parent.mkdir(parents=True, exist_ok=True)
        p.write_text(json.dumps(data, ensure_ascii=False, indent=2) + "\n", encoding="utf-8")
EOF
cp "$ICON" ohos/AppScope/resources/base/media/app_icon.png
cp "$ICON" ohos/entry/src/main/resources/base/media/icon.png

# 4. 构建（未签名 release HAP）。没有签名配置时 flutter 可能在打包后以非 0 退出（提示未签名），
#    只要 HAP 已生成就视为成功
set +e
flutter build hap --release < /dev/null
RC=$?
set -e
HAP="$(ls ohos/entry/build/default/outputs/default/*.hap 2>/dev/null | head -n 1)"
if [ -z "$HAP" ]; then
  find ohos -name '*.hap' -o -name '*.app' 2>/dev/null
  echo "error: 未找到 HAP（flutter build hap 退出码 $RC）" >&2
  exit 1
fi
[ "$RC" = 0 ] || echo "note: flutter build hap 退出码 $RC，但已生成未签名的 HAP" >&2
mkdir -p dist
OUT="dist/UotanWearBox-$VERSION-harmonyos-unsigned.hap"
cp "$HAP" "$OUT"
echo "Created $OUT (from $HAP)"
