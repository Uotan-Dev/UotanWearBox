import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:window_manager/window_manager.dart';

/// 是否为桌面端（Windows / macOS / Linux）。窗口管理、自绘标题栏按钮等只在桌面端生效
final bool isDesktop = !kIsWeb &&
    (Platform.isWindows || Platform.isMacOS || Platform.isLinux);

/// 拖动窗口（仅桌面端；移动端无窗口概念，直接忽略）
void startWindowDrag() {
  if (isDesktop) {
    windowManager.startDragging();
  }
}

/// Google Play 版：Android 只发布 Google Play 版
final bool isPlayStoreBuild = !kIsWeb && Platform.isAndroid;

/// Mac App Store 版：macOS 只发布 Mac App Store 版（运行在 App 沙盒中，不打包 adb / fastboot，
/// 见 macos/scripts/build_mac_app_store.sh）
final bool isMacAppStoreBuild = !kIsWeb && Platform.isMacOS;

/// Microsoft Store 版：Windows 只发布 Microsoft Store 版（打包为 MSIX，
/// 见 windows/scripts/build_msix.ps1）
final bool isMicrosoftStoreBuild = !kIsWeb && Platform.isWindows;

/// 鸿蒙版（HarmonyOS NEXT，用 Flutter 鸿蒙社区版构建，见 scripts/build_ohos.sh）。
/// 官方 Flutter 的 dart:io 没有 Platform.isOhos，按 operatingSystem 判断。
/// 目前以未签名 HAP 发布，由用户自行签名安装，不属于商店版本
final bool isOhos = !kIsWeb && Platform.operatingSystem == 'ohos';

/// 是否为应用商店分发版本（App Store / Google Play / Mac App Store / Microsoft Store）。
/// 商店政策不允许绕过商店自行下载更新，商店版本只提示有新版本
final bool isStoreBuild = !kIsWeb &&
    (Platform.isIOS ||
        isPlayStoreBuild ||
        isMacAppStoreBuild ||
        isMicrosoftStoreBuild);

/// 是否允许应用自行退出（iOS 不支持也不允许程序主动退出）
final bool canExitApp = kIsWeb || !Platform.isIOS;

/// 退出应用：桌面端关闭窗口，移动端退出 Activity
Future<void> closeApp() async {
  if (isDesktop) {
    await windowManager.close();
  } else {
    await SystemNavigator.pop();
  }
}
