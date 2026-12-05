# 柚坛手表助手（UOTAN WearBox）开发须知

面向在本仓库工作的开发者与 AI agent。本项目同时在多个应用商店上架，**修改代码前先确认改动会影响哪些分发版本，并遵守下方的商店要求**。这些规则大多来自真实的审核拒收，违反会导致再次被拒。

## 分发版本

| 版本 | 构建方式 | 编译开关（`lib/platform_support.dart`） | ADB / fastboot |
|---|---|---|---|
| 官网 macOS / Windows / Linux | `flutter build <平台>` | 无 | 调用 adb / fastboot 可执行文件（`lib/platform_tools.dart`） |
| 官网 Android APK | `flutter build apk` | 无 | 打包的 `libadb.so` / `libfastboot.so` |
| iOS App Store | `flutter build ipa --release` | `Platform.isIOS` | Dart 进程内 ADB，仅网络；无 fastboot |
| Google Play | `flutter build appbundle --release --dart-define=PLAY_STORE=true` | `isPlayStoreBuild` | Dart 进程内 ADB，仅网络；无 fastboot |
| Mac App Store | `macos/scripts/build_mac_app_store.sh` | `isMacAppStoreBuild`（`MAC_APP_STORE=true`） | Dart 进程内 ADB + fastboot，USB（`lib/usb`）与网络 |
| Microsoft Store | `windows/scripts/build_msix.ps1` | `isMicrosoftStoreBuild`（`MS_STORE=true`） | 随包安装的 adb / fastboot，adb 服务端口 15037 |

- `isStoreBuild`：所有商店版本。`adbInProcess` / `fastbootInProcess` / `fastbootSupported` 见 `lib/adb_runner.dart`。
- 包名 / Bundle ID：`com.gnayoah.wearbox`，Apple Team ID `P4444UX6NR`。
- 版本号在 `pubspec.yaml`（`版本名+构建号`），同一平台每次上传构建号必须递增；`lib/home_screen.dart` 的 `currentVersion` 需与版本名一致。

## 所有商店版本

- **不得绕过商店自行更新**：商店版只能提示有新版本，不能下载 / 安装更新包，也不能跳转到商店外的下载页。相关逻辑用 `isStoreBuild` 判断。
- **不显示「应用中心」**（`appCenterAvailable = !isStoreBuild`，`lib/app_prefs.dart`）。
- **隐私政策承诺不收集、不共享任何个人数据**（`lib/about/privacy.dart`、`privacy.html`、商店后台填写的隐私信息都按此声明）。新增任何联网上报、统计、崩溃收集、广告 SDK，都必须先改隐私政策和各商店的隐私问卷，否则不要加。
- 新增依赖前检查它是否引入原生库、权限、私有 API 或数据收集。

## 执行 adb / fastboot 命令

- 一律通过 `runAdb()` / `runFastboot()` / `runFastbootStreaming()`（`lib/adb_runner.dart`），**不要直接 `Process.run` / `Process.start` adb 或 fastboot**：iOS、Google Play、Mac App Store 版没有可执行文件，也不能创建子进程。
- 进程内实现（`lib/adb/adb_host.dart`、`lib/fastboot/fastboot_client.dart`）只支持现有功能用到的命令：adb 的 `devices / connect / disconnect / get-state / shell / reboot / push / pull / install`，fastboot 的 `devices / getvar / flash / reboot / --set-active / --disable-verity / --disable-verification`。**新功能用到其他命令时，要么在进程内实现里补上，要么按平台隐藏该功能**，并在对应版本上实测。
- 只有 `fastbootSupported` 为 true 时才显示刷机相关入口。

## iOS（App Store）

- 沙盒禁止创建子进程，只能通过网络 ADB（`adb tcpip` / 「ADB 调试 - 网络」）连接，不支持 Android 11+「无线调试」配对码。
- 仅支持 iPhone（`TARGETED_DEVICE_FAMILY = 1`）。
- `ios/Runner/Info.plist` 必须保留相机、相册、定位的用途说明（file_picker 引用了这些 API，缺少会被 ITMS-90683 拒收）。
- 必须保留隐私清单 `ios/Runner/PrivacyInfo.xcprivacy`，新增使用「需声明原因的 API」的代码或依赖时同步更新。

## Google Play

- **所有原生库必须按 16 KB 页对齐**。Google 的 `libadb.so` / `libfastboot.so` 未对齐，Play 版在 `android/app/build.gradle.kts` 中排除（读取 dart-defines 中的 `PLAY_STORE=true`），新增原生库前先检查对齐。
- 只打包 arm64-v8a。
- 构建后检查：`unzip -l app-release.aab | grep '\.so$'` 不应出现 libadb / libfastboot，`llvm-objdump -p` 的 LOAD 段对齐应为 `2**14` 或更大。

## Mac App Store

App 运行在沙盒中，审核会扫描包内所有二进制。

- **不得打包 Google 的 adb / fastboot 或其他第三方预编译可执行文件**：Google 的二进制静态链接了 LLVM libunwind，引用非公开 API `__dyld_find_unwind_sections`，被 Guideline 2.5.1 拒收。Mac App Store 版的 ADB / fastboot 由 Dart 实现，USB 收发由 `macos/Runner/UsbTransport.swift` 完成；`bundle_platform_tools.sh` 在 `WEARBOX_MAC_APP_STORE=YES` 时不复制 platform-tools。
- **不得使用非公开 API**，也不得通过 `dlsym`、混淆、改符号名等方式规避扫描（可能导致开发者账号被处理）。上传前检查：
  ```sh
  find "<App>.app" -type f | while read f; do file "$f" | grep -q Mach-O && nm -u "$f" | grep -iE '_dyld_|_priv'; done
  ```
- **USB 只能使用 IOUSBLib（`IOUSBInterfaceInterface`）**：沙盒的 `com.apple.security.device.usb` 只允许打开 `IOUSBDeviceUserClientV2` / `IOUSBInterfaceUserClientV3`，IOUSBHost 框架在沙盒中无法打开接口。ADB / fastboot 接口是厂商自定义类（0xff），IOKit 不能只按类 / 子类 / 协议匹配，需遍历 `IOUSBHostInterface` 后自行筛选。
- **entitlements 只保留确有对应功能的项**（`macos/Runner/MacAppStore.entitlements`）：`app-sandbox`、`device.usb`（USB 连接手表）、`network.client`（网络 ADB、检查更新）、`files.user-selected.read-write`（打开 / 保存面板）、`files.downloads.read-write`（截图、录屏、导出默认保存到「下载」）。审核会要求说明每一项的用途（Guideline 2.4.5(i)），不要新增用不到的权限；新增前先确认确有功能需要并准备好说明。
- 插件资源包（`Contents/Resources/*.bundle`）的独立开发签名会被 ITMS-90284 拒收，构建脚本会去掉其签名，不要删除这段逻辑。
- 必须保留 `macos/Runner/PrivacyInfo.xcprivacy`，`Info.plist` 中 `ITSAppUsesNonExemptEncryption = false`。
- 导出前检查 entitlements 与签名：
  ```sh
  codesign -d --entitlements - --xml "<App>.app" | plutil -p -
  ```

## Microsoft Store

- 使用随 MSIX 安装的 adb / fastboot（与 exe 同目录），adb 服务使用独立端口 15037（`storeAdbPort`），退出时关闭（`windows/runner/main.cpp`）。

## 发布前自查

1. 改动涉及的每个分发版本都已构建通过，商店版用对应的编译开关构建。
2. 涉及 ADB / fastboot 的功能在进程内实现的版本（iOS / Google Play / Mac App Store）上实测过。
3. 按上面各商店的检查命令确认：无私有 API 符号、无未对齐原生库、entitlements / 权限说明 / 隐私清单与功能一致。
4. 本地化字符串修改 `lib/l10n/*.arb` 后运行：
   ```sh
   flutter gen-l10n --arb-dir lib/l10n --template-arb-file app_en.arb --output-dir lib/l10n
   ```

## 其他约定

- 提交信息格式：`feat(scope): 中文描述`（或 `fix` / `build` 等），直接提交到 `main`。
- `android/key.properties` 与签名文件不得提交。
