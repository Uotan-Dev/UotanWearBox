# adb / fastboot 集成

柚坛手表助手不内置 ADB 协议实现，所有设备操作都通过调用本机的 `adb` 与 `fastboot` 可执行文件完成。

## 可执行文件路径解析

源码：[lib/platform_tools.dart](../lib/platform_tools.dart)

所有 adb / fastboot 调用都应通过 [lib/adb_runner.dart](../lib/adb_runner.dart) 的 `runAdb` / `runFastboot`，**不要直接 `Process.run('adb')`**：

```dart
import 'adb_runner.dart';

final ProcessResult result = await runAdb(<String>['devices']);
```

Windows / Linux 上二者等价于 `Process.run(adbPath, args, environment: toolEnvironment)`；iOS、Android、macOS 不运行 adb / fastboot 可执行文件，见下文「进程内 ADB 与 fastboot」。

解析规则：

- **Windows**：直接返回 `adb` / `fastboot`，依赖 PATH（或与程序同目录的 platform-tools）。Microsoft Store 版（`MS_STORE`）固定使用 exe 同目录随包安装的 `adb.exe` / `fastboot.exe`，adb 服务端口为 15037，App 退出时由 `windows/runner/main.cpp` 执行 `kill-server`。
- **Linux**：从桌面环境启动的应用可能拿不到 shell 的 PATH，因此按以下顺序查找第一个存在的文件：
  1. 随应用打包：可执行文件同目录下的 `platform-tools`
  2. `$ANDROID_HOME/platform-tools`、`$ANDROID_SDK_ROOT/platform-tools`
  3. 进程环境中的 `PATH`
  4. 常见安装位置：`/usr/local/bin`、Linuxbrew、`~/Android/Sdk/platform-tools`、`~/platform-tools`、`/usr/bin`
  5. 都找不到时回退为裸命令名
- 解析结果在首次访问时缓存，进程生命周期内不再重新查找。

### macOS 不打包 platform-tools

macOS 只发布 Mac App Store 版，不打包 Google 的 adb / fastboot：其静态链接的 LLVM libunwind 引用了非公开 API `__dyld_find_unwind_sections`，App Store 审核拒收（Guideline 2.5.1）。macOS 上的 ADB 与 fastboot 由 Dart 在进程内实现，见下文。

## 设备枚举与信息采集

源码：[lib/utils.dart](../lib/utils.dart)、[lib/adb_device_info.dart](../lib/adb_device_info.dart)

`fetchAdbDevices()` 解析 `adb devices` 输出中状态为 `device` 的行，并对每台设备逐项采集信息，组装成 `AdbDeviceInfo`：

| 字段 | 来源 |
| :--- | :--- |
| 品牌 / 型号 / 序列号 | `getprop ro.product.brand` / `ro.product.model` / `ro.serialno` |
| Android 版本 / API | `ro.build.version.release` / `ro.build.version.sdk` |
| 安全补丁 / 软件版本 | `ro.build.version.security_patch` / `ro.build.version.incremental` |
| CPU 架构 | `ro.product.cpu.abi` |
| 内存 | `cat /proc/meminfo`（`MemTotal - MemAvailable`） |
| 存储 | 依次尝试 `df -k /data`、`df -k /storage/emulated`、`df -h /data` |
| 分辨率 / DPI | `wm size` / `wm density` |
| BL 锁状态 | `ro.boot.verifiedbootstate`：`red` 视为 unlocked，其余视为 locked |
| 运行时间 / 内核 | `uptime` / `uname -r` |
| 电池 | `dumpsys battery` 中的 level、health、voltage、temperature（÷10 得到 ℃） |

`checkAdbDevicesPeriodically()` 每 **3 秒**调用一次 `fetchAdbDevices()` 并通过回调更新 `HomeScreen`。注意每台设备每轮会执行二十余条 adb 命令，新增采集项时请考虑轮询开销。

## 命令调用约定

### 多设备

- 主页（`page1.dart`、`utils.dart`）通过 `adb -s <adbId>` 指定设备。
- 大部分功能页**未**传 `-s`，默认作用于唯一连接的设备；连接多台设备时 adb 会报错 `more than one device`。新增功能时建议优先支持 `-s`。

### 连接检查

各功能页在执行命令前运行 `adb devices`，若无 `\tdevice` 行则弹窗提示「请先连接设备」。fastboot 功能使用 `fastboot devices` 做同样检查。

### 同步与流式执行

| 场景 | 方式 | 示例 |
| :--- | :--- | :--- |
| 短命令、只关心结果 | `Process.run`，检查 `exitCode` 与 `stderr` | 大部分功能 |
| 长时间运行、需要实时日志 | `Process.start`，监听 `stdout` / `stderr` 流 | APK 安装、fastboot 刷写 |
| 可能卡死的命令 | `Process.run(...).timeout(...)`，捕获 `TimeoutException` | 电池、内存模块 |

### 错误处理

推荐模式（参考 `function/battery.dart` 的 `_runAdb`）：

```dart
Future<ProcessResult?> _runAdb(List<String> args) async {
  if (_busy) return null;                 // 防止重复点击
  if (!await _ensureDeviceConnected()) return null;
  setState(() => _busy = true);
  try {
    final ProcessResult result =
        await Process.run(adbPath, args).timeout(_adbTimeout);
    if (result.exitCode != 0) {
      _showErrorDialog(result.stderr.toString().trim());
    }
    return result;
  } on TimeoutException {
    _showErrorDialog('ADB 命令超时，请检查设备连接后重试。');
    return null;
  } finally {
    if (mounted) setState(() => _busy = false);
  }
}
```

要点：

- 参数以 `List<String>` 传入，不要拼接成一条 shell 字符串，避免空格、引号和注入问题
- `await` 之后访问 `context` / `setState` 前检查 `mounted`
- 用户可见的错误文案应走 l10n（部分旧代码仍硬编码中文，修改时可顺手迁移）

## 无线调试

源码：[lib/wireless.dart](../lib/wireless.dart)

用户输入 `IP:端口` 后执行 `adb connect <target>`，连接成功后设备会出现在 `adb devices` 中，由轮询自动识别。电脑与手表需处于同一子网。

## 进程内 ADB 与 fastboot（iOS / Android / macOS）

源码：[lib/adb/](../lib/adb/)、[lib/fastboot/](../lib/fastboot/)、[lib/usb/](../lib/usb/)、[lib/adb_runner.dart](../lib/adb_runner.dart)

iOS 沙盒禁止创建子进程；Android 不打包 adb（未按 16 KB 页对齐，Google Play 拒收）；macOS 不打包 adb / fastboot（引用非公开 API，App Store 拒收）。因此这三个平台用纯 Dart 实现了 ADB 主机端协议，`runAdb` 会把命令行参数交给 `AdbHost` 模拟执行，输出格式与桌面 adb 保持一致，各功能页无需区分平台（`adbInProcess`）。

| 文件 | 说明 |
| :--- | :--- |
| `adb_protocol.dart` | 24 字节消息头编解码（CNXN / AUTH / OPEN / OKAY / WRTE / CLSE） |
| `adb_key.dart` | 2048 位 RSA 密钥生成、token 签名、Android 格式公钥（adbkey.pub） |
| `adb_connection.dart` | 传输层（TCP / USB）、认证、多路复用流、shell v2（区分 stdout/stderr/退出码）、sync（STAT/LIST/SEND/RECV） |
| `adb_host.dart` | 模拟 `devices`、`connect`、`disconnect`、`-s`、`shell`、`push`、`pull`（含目录）、`install`、`reboot`；macOS 上 `devices` 会自动连接 USB 设备 |
| `usb/usb_transport.dart` + `macos/Runner/UsbTransport.swift` | macOS：通过 IOUSBLib 打开设备的 ADB（类 0xff / 子类 0x42 / 协议 1）或 fastboot（协议 3）接口收发数据。App 沙盒的 `device.usb` 只允许 `IOUSBInterfaceUserClientV3`，不能使用 IOUSBHost 框架 |
| `fastboot/fastboot_client.dart` | macOS：模拟 `devices`、`getvar`、`flash`（A/B 槽位、逻辑分区先 resize）、`--disable-verity` / `--disable-verification`、`--set-active`、`reboot` |
| `fastboot/sparse_image.dart` | 超过设备 `max-download-size` 的镜像拆分为多段 sparse 镜像（单元测试：`test/sparse_image_test.dart`） |

要点：

- 网络连接仅支持传统网络调试（`adb tcpip 5555` / 「ADB 调试（网络）」）。Android 11+「无线调试」需要配对码（SPAKE2）+ TLS，暂不支持，连接时会给出提示
- 密钥首次使用时在后台 isolate 生成，保存在 SharedPreferences（`adb_host_key`）；首次连接需在手表上点「允许」
- 连接过的设备记录在 `adb_known_targets`，App 回到前台或轮询时自动静默重连（只接受已授权的设备）
- `install` 先推送到 `/data/local/tmp` 再执行 `pm install`，结束后删除临时文件
- USB 连接只在 macOS 上提供；iOS 与 Android 只能通过网络连接，隐藏刷机工具（`fastbootSupported`），`runFastboot` 直接返回失败
- macOS 上 USB 设备被其他程序（自行运行的 adb、Android File Transfer）占用时无法打开，首页会提示用户退出这些程序
- iOS 上导出文件（截屏、录屏、提取 APK、文件管理下载）保存在 App 文稿目录，在「文件」App ›「我的 iPhone」›「柚坛手表助手」中可见；macOS 默认保存到「下载」
- 协议单元测试：`flutter test test/adb_host_test.dart`（内置一个模拟 adbd，会校验 RSA 签名与公钥格式）
