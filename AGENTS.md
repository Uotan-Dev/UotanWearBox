# 柚坛手表助手（UOTAN WearBox）开发须知

面向在本仓库工作的开发者与 AI agent。本项目同时在多个应用商店上架，**修改代码前先确认改动会影响哪些分发版本，并遵守下方的商店要求**。这些规则大多来自真实的审核拒收，违反会导致再次被拒。

## 分发版本

| 版本 | 构建方式 | 编译开关（`lib/platform_support.dart`） | ADB / fastboot |
|---|---|---|---|
| 官网 Linux（x86_64 / aarch64 / loongarch64 / riscv64） | `linux/scripts/build_linux.sh`（AppImage） | 无 | 调用 adb / fastboot 可执行文件（`lib/platform_tools.dart`） |
| iOS App Store | `flutter build ipa --release` | `Platform.isIOS` | Dart 进程内 ADB，仅网络；无 fastboot |
| Android（只发布 Google Play 版） | `flutter build appbundle --release` | `isPlayStoreBuild`（等同 `Platform.isAndroid`） | Dart 进程内 ADB，仅网络；无 fastboot |
| macOS（只发布 Mac App Store 版） | `macos/scripts/build_mac_app_store.sh`（导出 .pkg） | `isMacAppStoreBuild`（等同 `Platform.isMacOS`） | Dart 进程内 ADB + fastboot，USB（`lib/usb`）与网络 |
| Windows（只发布 Microsoft Store 版） | `windows/scripts/build_msix.ps1`（导出 .msix） | `isMicrosoftStoreBuild`（等同 `Platform.isWindows`） | 随包安装的 adb / fastboot，adb 服务端口 15037 |
| 鸿蒙（未签名 HAP，用户自签） | `scripts/build_ohos.sh`（Flutter 鸿蒙社区版，Actions 见 `harmonyos.yml`） | `isOhos`（`Platform.operatingSystem == 'ohos'`） | Dart 进程内 ADB，仅网络；无 fastboot |

- `isStoreBuild`：所有商店版本。`adbInProcess` / `fastbootInProcess` / `fastbootSupported` 见 `lib/adb_runner.dart`。
- 包名 / Bundle ID：`com.gnayoah.wearbox`，Apple Team ID `P4444UX6NR`。
- 版本号在 `pubspec.yaml`（`版本名+构建号`），同一平台每次上传构建号必须递增；`lib/home_screen.dart` 的 `currentVersion` 需与版本名一致。

## 所有商店版本

- **不得绕过商店自行更新**：商店版只能提示有新版本，不能下载 / 安装更新包，也不能跳转到商店外的下载页。相关逻辑用 `isStoreBuild` 判断。
- **不提供下载、安装其他 App 的功能**：原「应用中心」已整体移除，不要重新加入。
- **隐私政策承诺不收集、不共享任何个人数据**（`lib/about/privacy.dart`、`privacy.html`、商店后台填写的隐私信息都按此声明）。新增任何联网上报、统计、崩溃收集、广告 SDK，都必须先改隐私政策和各商店的隐私问卷，否则不要加。
- 新增依赖前检查它是否引入原生库、权限、私有 API 或数据收集。

## 执行 adb / fastboot 命令

- 一律通过 `runAdb()` / `runFastboot()` / `runFastbootStreaming()`（`lib/adb_runner.dart`），**不要直接 `Process.run` / `Process.start` adb 或 fastboot**：iOS、Android、macOS 没有 adb / fastboot 可执行文件（iOS 与 macOS 沙盒也不允许随意创建子进程）。
- 进程内实现（`lib/adb/adb_host.dart`、`lib/fastboot/fastboot_client.dart`）只支持现有功能用到的命令：adb 的 `devices / connect / disconnect / get-state / shell / reboot / push / pull / install`，fastboot 的 `devices / getvar / flash / reboot / --set-active / --disable-verity / --disable-verification`。**新功能用到其他命令时，要么在进程内实现里补上，要么按平台隐藏该功能**，并在对应版本上实测。
- 只有 `fastbootSupported` 为 true 时才显示刷机相关入口。

## iOS（App Store）

- 沙盒禁止创建子进程，只能通过网络 ADB（`adb tcpip` / 「ADB 调试 - 网络」）连接，不支持 Android 11+「无线调试」配对码。
- 仅支持 iPhone（`TARGETED_DEVICE_FAMILY = 1`）。
- `ios/Runner/Info.plist` 必须保留相机、相册、定位的用途说明（file_picker 引用了这些 API，缺少会被 ITMS-90683 拒收）。
- 必须保留隐私清单 `ios/Runner/PrivacyInfo.xcprivacy`，新增使用「需声明原因的 API」的代码或依赖时同步更新。

## Android（Google Play）

Android 不再区分官网版与 Play 版，所有 Android 包都按 Google Play 的要求构建。

- **不得重新加入 `libadb.so` / `libfastboot.so` 等预编译可执行文件**：Google 的 Android 版 adb / fastboot 未按 16 KB 页对齐，Play 拒收；Android 上的 ADB 由 Dart 在进程内实现。
- **所有原生库必须按 16 KB 页对齐**，新增带原生库的依赖前先检查。
- `build.gradle.kts` 中的 `abiFilters` 不会过滤 Flutter 自身的库，AAB 实际包含 arm64-v8a、armeabi-v7a、x86_64 三种架构（Play 会按设备分发），每种架构的库都要满足 16 KB 对齐。
- 不得自行下载安装 APK（包括应用内更新），Play 政策禁止绕过商店更新。
- 构建后检查：`unzip -l app-release.aab | grep '\.so$'` 只应有 Flutter 与插件的库，`llvm-objdump -p` 的 LOAD 段对齐应为 `2**14` 或更大。

## macOS（Mac App Store）

macOS 不再区分官网版与 Mac App Store 版，所有 macOS 包（包括 `flutter build macos`、`flutter run`）都是沙盒版本，按 Mac App Store 的要求构建。

App 运行在沙盒中，审核会扫描包内所有二进制。

- **不得打包 Google 的 adb / fastboot 或其他第三方预编译可执行文件**：Google 的二进制静态链接了 LLVM libunwind，引用非公开 API `__dyld_find_unwind_sections`，被 Guideline 2.5.1 拒收。macOS 的 ADB / fastboot 由 Dart 实现，USB 收发由 `macos/Runner/UsbTransport.swift` 完成。**不要重新加入 platform-tools 下载 / 打包脚本或构建阶段**。
- **不得使用非公开 API**，也不得通过 `dlsym`、混淆、改符号名等方式规避扫描（可能导致开发者账号被处理）。上传前检查：
  ```sh
  find "<App>.app" -type f | while read f; do file "$f" | grep -q Mach-O && nm -u "$f" | grep -iE '_dyld_|_priv'; done
  ```
- **USB 只能使用 IOUSBLib（`IOUSBInterfaceInterface`）**：沙盒的 `com.apple.security.device.usb` 只允许打开 `IOUSBDeviceUserClientV2` / `IOUSBInterfaceUserClientV3`，IOUSBHost 框架在沙盒中无法打开接口。ADB / fastboot 接口是厂商自定义类（0xff），IOKit 不能只按类 / 子类 / 协议匹配，需遍历 `IOUSBHostInterface` 后自行筛选。
- **entitlements 只保留确有对应功能的项**（`macos/Runner/Release.entitlements`；`DebugProfile.entitlements` 与之相同，另加调试所需的 `allow-jit`、`network.server`，不会进入上架包）：`app-sandbox`、`device.usb`（USB 连接手表）、`network.client`（网络 ADB、检查更新）、`files.user-selected.read-write`（打开 / 保存面板）、`files.downloads.read-write`（截图、录屏、导出默认保存到「下载」）。审核会要求说明每一项的用途（Guideline 2.4.5(i)），不要新增用不到的权限；新增前先确认确有功能需要并准备好说明。
- 插件资源包（`Contents/Resources/*.bundle`）的独立开发签名会被 ITMS-90284 拒收，Release 构建阶段「Strip resource bundle signatures」（`macos/scripts/strip_resource_bundle_signatures.sh`）会去掉其签名，不要删除。
- 必须保留 `macos/Runner/PrivacyInfo.xcprivacy`，`Info.plist` 中 `ITSAppUsesNonExemptEncryption = false`。
- 导出前检查 entitlements 与签名：
  ```sh
  codesign -d --entitlements - --xml "<App>.app" | plutil -p -
  ```

## Windows（Microsoft Store）

Windows 不再区分官网版与 Microsoft Store 版，所有 Windows 包（包括 `flutter build windows`、`flutter run`）都按 Microsoft Store 版的要求构建，只以 MSIX 发布。

- 只使用随包安装的 adb / fastboot（与 exe 同目录，来自 `windows/scripts/bundle_platform_tools.ps1` 下载并校验 Google 签名的 platform-tools），不查找 PATH 中用户自行安装的版本；`windows/platform-tools` 缺失时 CMake 直接报错。
- adb 服务使用独立端口 15037（`storeAdbPort`），App 退出时 `kill-server`（`windows/runner/main.cpp`）。
- 包声明 `runFullTrust`（运行 adb / fastboot 需要），提交时在「受限功能」中说明用途；`capabilities` 只保留 `internetClient`，不要新增用不到的功能。
- 每次提交递增 `pubspec.yaml` 的 `msix_config.msix_version`（第四段必须为 0）。

## 鸿蒙（未签名 HAP）

- 用 Flutter 鸿蒙社区版（CPF-Flutter/flutter_flutter）构建，与华为 Command Line Tools 版本必须配套（见 `.github/workflows/harmonyos.yml`）。
- `ohos/` 工程和鸿蒙插件依赖（`*_ohos`、`file_picker_ohos`）只在 `scripts/build_ohos.sh` 中临时生成 / 添加，**不要提交 `ohos/` 或把这些 git 依赖写进 `pubspec.yaml`**，以免影响其他平台。
- 新增插件前确认有鸿蒙实现，没有的要在鸿蒙上隐藏对应功能（窗口管理、拖放等桌面插件已用 `isDesktop` 隔离）。
- 目前不上架 AppGallery，不属于 `isStoreBuild`；若改为上架，需按商店版本处理更新提示与隐私声明。

## 发布前自查

1. 改动涉及的每个分发版本都已构建通过，商店版用对应的编译开关构建。
2. 涉及 ADB / fastboot 的功能在进程内实现的版本（iOS / Android / macOS）上实测过。
3. 按上面各商店的检查命令确认：无私有 API 符号、无未对齐原生库、entitlements / 权限说明 / 隐私清单与功能一致。
4. 本地化字符串修改 `lib/l10n/*.arb` 后运行：
   ```sh
   flutter gen-l10n --arb-dir lib/l10n --template-arb-file app_en.arb --output-dir lib/l10n
   ```

## 其他约定

- 提交信息格式：`feat(scope): 中文描述`（或 `fix` / `build` 等），直接提交到 `main`。
- `android/key.properties` 与签名文件不得提交。
