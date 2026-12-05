# 开发与发布

## 环境要求

- Flutter SDK（Dart `^3.5.0`），已启用对应桌面平台：

  ```bash
  flutter config --enable-windows-desktop --enable-macos-desktop --enable-linux-desktop
  ```

- 各平台构建工具链：
  - **Windows**：Visual Studio，含「使用 C++ 的桌面开发」工作负载
  - **macOS**：Xcode + CocoaPods
  - **Linux**：`clang`、`cmake`、`ninja-build`、`pkg-config`、`libgtk-3-dev`
- Android platform-tools（`adb` / `fastboot`）：Windows 必须先运行 `windows/scripts/bundle_platform_tools.ps1`（否则构建报错）；Linux 需自行加入 PATH 或运行对应的 bundle 脚本；iOS、Android、macOS 版在 App 内实现 ADB，不需要。

## 本地运行

```bash
flutter pub get
```

```bash
flutter run -d windows
```

将 `windows` 替换为 `macos` 或 `linux` 即可在对应平台运行。

静态检查（规则见 `analysis_options.yaml`，基于 `flutter_lints`）：

```bash
flutter analyze
```

## 构建

```bash
flutter build windows --release
```

产物位置：

| 平台 | 路径 |
| :--- | :--- |
| Windows | `build/windows/x64/runner/Release/` |
| macOS | `build/macos/Build/Products/Release/Uotan WearBox.app` |
| Linux | `build/linux/x64/release/bundle/` |

### Windows 发布注意

Windows 只发布 Microsoft Store 版（MSIX），`flutter build windows` / `flutter run` 得到的也是商店版行为（`isMicrosoftStoreBuild` 等同 `Platform.isWindows`）。

运行 `windows/scripts/bundle_platform_tools.ps1` 会下载 Google 官方 platform-tools 到 `windows/platform-tools/`（校验 Google 签名，已加入 `.gitignore`），构建时把 `adb.exe`、`AdbWinApi.dll`、`AdbWinUsbApi.dll`、`fastboot.exe` 安装到 exe 同目录；App 只使用这里的版本，目录缺失时 CMake 直接报错。

### Microsoft Store（MSIX）

```powershell
powershell -ExecutionPolicy Bypass -File windows/scripts/build_msix.ps1
```

产物为 `build/windows/msix/WearBox.msix`，直接上传到 Partner Center。

- 首次使用前，把 `pubspec.yaml` → `msix_config` 中的 `identity_name`、`publisher`、`publisher_display_name`、`display_name` 改成 Partner Center「产品标识」中的值
- 更新检查只提示不跳转下载；只使用随包安装的 adb / fastboot（独立端口 15037，退出时关闭 adb 服务）
- 包声明 `runFullTrust`（运行 adb / fastboot 需要），提交时需在「受限功能」中说明用途
- 每次提交前递增 `msix_version`（第四段必须为 0）

### macOS 发布注意

- Bundle ID：`com.gnayoah.wearbox`，产品名：`Uotan WearBox`（见 `macos/Runner/Configs/AppInfo.xcconfig`）
- macOS 只发布 Mac App Store 版：App 沙盒（`Runner/Release.entitlements`），不打包 adb / fastboot，ADB 与 fastboot 在 App 内通过 USB 实现，详见 [adb-integration.md](adb-integration.md#进程内-adb-与-fastbootios--android--macos)
- 上架包用 `macos/scripts/build_mac_app_store.sh` 归档并导出 `.pkg`，上传前按 [AGENTS.md](../AGENTS.md) 中 Mac App Store 一节检查
- 构建阶段「Strip resource bundle signatures」在 Release 中去掉插件资源包的独立签名（否则 ITMS-90284），不要删除

## 版本号

版本号需要在两处同步修改：

1. `pubspec.yaml` 的 `version`，例如 `17.0.1+10`，以及 `msix_config.msix_version`（例如 `17.0.1.0`）
2. `lib/home_screen.dart` 中的 `currentVersion`（例如 `'17.0.1'`），用于更新检查比较

## 更新检查

启动时 `HomeScreen` 依次执行：

1. 请求 `https://wear.gnayoah.com`，失败则提示网络错误
2. 请求 `https://wear.gnayoah.com/version/windows.txt`，格式：

   ```
   [version]16.3
   [date]2026-10-26
   ```

3. 若远程 `[version]` 大于本地 `currentVersion`，弹出更新对话框（可关闭，非强制）

发布新版本时，先上传安装包，再更新服务器上的 `windows.txt`。注意版本以 `double` 比较，`16.10` 会被视为小于 `16.9`，次版本号请避免超过一位数，或改为语义化版本比较。

## 提交规范

提交信息格式为 `type(scope): 中文描述`，例如：

```
fix(layout): 优化页面布局，调整GridView以适应不同屏幕宽度
feat(update): 取消强制更新，更新弹窗可关闭
```

常用 type：`feat`、`fix`、`docs`、`refactor`、`chore`。
