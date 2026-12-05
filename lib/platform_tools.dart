import 'dart:io';

import 'package:flutter/services.dart';

import 'platform_support.dart';

/// Windows（Microsoft Store 版）随 App 打包的 adb 所用的服务端口，
/// 与用户自行安装的 adb（默认 5037）互不干扰；与退出时 kill-server 使用的端口保持一致
/// （windows/runner/main.cpp）。Mac App Store 版不打包 adb（见 adb_runner.dart 的 adbInProcess）
const String storeAdbPort = '15037';

/// 解析 adb / fastboot 可执行文件路径（Windows / Linux 使用；iOS、Android、macOS
/// 由 Dart 在进程内实现 ADB，见 adb_runner.dart 的 adbInProcess）。
///
/// Linux 上从桌面环境启动的应用可能拿不到 shell 的 PATH，
/// 直接 Process.run('adb') 会找不到命令，所以需要按常见安装位置主动查找。
String get adbPath => _adbPath ??= _resolveTool('adb');
String get fastbootPath => _fastbootPath ??= _resolveTool('fastboot');

String? _adbPath;
String? _fastbootPath;

/// 运行 adb / fastboot 时附加的环境变量；为 null 时沿用当前进程环境。
Map<String, String>? toolEnvironment;

const MethodChannel _channel = MethodChannel('wearbox/platform_tools');

/// 启动时调用：Windows（Microsoft Store 版）改用独立的 adb 服务端口
Future<void> initPlatformTools() async {
  if (isMicrosoftStoreBuild) {
    toolEnvironment = <String, String>{
      'ANDROID_ADB_SERVER_PORT': storeAdbPort,
    };
  }
}

/// macOS：Android File Transfer（含菜单栏常驻的 Agent）是否在运行。
/// 它会独占通过 USB 连接的安卓设备，导致 adb 无法识别手表
Future<bool> isAndroidFileTransferRunning() async {
  if (!Platform.isMacOS) {
    return false;
  }
  try {
    return await _channel.invokeMethod<bool>('isAndroidFileTransferRunning') ??
        false;
  } catch (_) {
    return false;
  }
}

String _resolveTool(String name) {
  // Windows（只发布 Microsoft Store 版）：使用与 exe 同目录、随包安装的 platform-tools，
  // 不依赖 PATH 中用户自行安装的版本（见 windows/scripts/bundle_platform_tools.ps1）
  if (isMicrosoftStoreBuild) {
    return '${File(Platform.resolvedExecutable).parent.path}\\$name.exe';
  }
  if (!Platform.isLinux) {
    return name;
  }

  // 随应用打包的 platform-tools：可执行文件同目录下的 platform-tools（见 linux/scripts/build_linux.sh）
  final String bundled =
      '${File(Platform.resolvedExecutable).parent.path}/platform-tools';
  final Map<String, String> env = Platform.environment;
  final String home = env['HOME'] ?? '';
  final List<String> dirs = <String>[
    bundled,
    if (env['ANDROID_HOME'] != null) '${env['ANDROID_HOME']}/platform-tools',
    if (env['ANDROID_SDK_ROOT'] != null)
      '${env['ANDROID_SDK_ROOT']}/platform-tools',
    ...?env['PATH']?.split(':'),
    '/usr/local/bin',
    '/home/linuxbrew/.linuxbrew/bin',
    '$home/Android/Sdk/platform-tools',
    '$home/platform-tools',
    '/usr/bin',
  ];

  for (final String dir in dirs) {
    if (dir.isEmpty) {
      continue;
    }
    final File file = File('$dir/$name');
    if (file.existsSync()) {
      return file.path;
    }
  }
  return name;
}
