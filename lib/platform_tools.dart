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

/// Windows：电脑上是否有其他 adb 服务在运行（Android Studio、scrcpy、自行安装的 adb 等，
/// 默认端口 5037，或用户环境变量 ANDROID_ADB_SERVER_PORT 指定的端口）。
/// 同一时间只有一个 adb 服务能占用 USB 连接的手表，它会导致随包的 adb 识别不到设备。
/// 只用于提示用户，不会结束该服务
Future<bool> isOtherAdbServerRunning() async {
  if (!isMicrosoftStoreBuild) {
    return false;
  }
  final Set<int> ports = <int>{5037};
  final int? envPort =
      int.tryParse(Platform.environment['ANDROID_ADB_SERVER_PORT'] ?? '');
  if (envPort != null && envPort > 0 && envPort < 65536) {
    ports.add(envPort);
  }
  ports.remove(int.parse(storeAdbPort));
  for (final int port in ports) {
    if (await _isAdbServerListening(port)) {
      return true;
    }
  }
  return false;
}

/// 向本机端口发送 adb 的 host:version 请求，回复 OKAY 即为 adb 服务
Future<bool> _isAdbServerListening(int port) async {
  Socket? socket;
  try {
    socket = await Socket.connect(InternetAddress.loopbackIPv4, port,
        timeout: const Duration(milliseconds: 500));
    const String request = 'host:version';
    socket.write(
        '${request.length.toRadixString(16).padLeft(4, '0')}$request');
    await socket.flush();
    final List<int> reply = <int>[];
    await for (final List<int> chunk
        in socket.timeout(const Duration(seconds: 1))) {
      reply.addAll(chunk);
      if (reply.length >= 4) {
        break;
      }
    }
    return reply.length >= 4 && String.fromCharCodes(reply.take(4)) == 'OKAY';
  } catch (_) {
    return false;
  } finally {
    socket?.destroy();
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
