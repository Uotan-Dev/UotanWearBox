import 'dart:async';

import 'package:flutter/services.dart';

/// USB 接口协议号（接口类 0xff / 子类 0x42）
class UsbProtocol {
  static const int adb = 0x01;
  static const int fastboot = 0x03;
}

/// 一个可用的 ADB / fastboot USB 接口
class UsbInterfaceInfo {
  UsbInterfaceInfo(this.id, this.serial, this.product);

  /// IORegistry 中的接口 ID，打开时使用
  final int id;
  final String serial;
  final String product;
}

/// 接口被其他程序（Android File Transfer、自行安装的 adb 等）独占
class UsbBusyException implements Exception {
  const UsbBusyException(this.message);
  final String message;
  @override
  String toString() => message;
}

/// macOS 上通过 IOUSBHost 直接访问 USB 设备（macos/Runner/UsbTransport.swift）。
///
/// Mac App Store 版不打包 adb / fastboot 可执行文件，由 Dart 实现 ADB 与 fastboot 协议，
/// 这里只提供原始的 USB 收发。
class UsbTransport {
  static const MethodChannel _methods = MethodChannel('wearbox/usb');
  static const EventChannel _events = EventChannel('wearbox/usb/events');

  static StreamSubscription<dynamic>? _subscription;
  static final Map<int, UsbChannel> _channels = <int, UsbChannel>{};

  static void _ensureListening() {
    _subscription ??= _events.receiveBroadcastStream().listen((dynamic event) {
      if (event is! Map) {
        return;
      }
      final int? handle = event['handle'] as int?;
      if (handle == null) {
        return;
      }
      final UsbChannel channel =
          _channels.putIfAbsent(handle, () => UsbChannel._(handle));
      final Object? data = event['data'];
      if (data is Uint8List) {
        channel._input.add(data);
      }
      if (event['closed'] == true) {
        final String error = (event['error'] as String?) ?? '';
        channel._onClosed(error.isEmpty ? null : error);
      }
    });
  }

  static Future<List<UsbInterfaceInfo>> list(int protocol) async {
    final List<dynamic>? raw = await _methods
        .invokeMethod<List<dynamic>>('list', <String, Object>{'protocol': protocol});
    return <UsbInterfaceInfo>[
      for (final dynamic item in raw ?? const <dynamic>[])
        if (item is Map)
          UsbInterfaceInfo(
            (item['id'] as num).toInt(),
            (item['serial'] as String?) ?? '',
            (item['product'] as String?) ?? '',
          ),
    ];
  }

  static Future<UsbChannel> open(int id, int protocol) async {
    _ensureListening();
    final int handle;
    try {
      handle = (await _methods.invokeMethod<int>(
          'open', <String, Object>{'id': id, 'protocol': protocol}))!;
    } on PlatformException catch (e) {
      if (e.code == 'busy') {
        throw UsbBusyException(e.message ?? 'USB device is busy');
      }
      throw UsbIoException(e.message ?? e.code);
    }
    return _channels.putIfAbsent(handle, () => UsbChannel._(handle));
  }
}

class UsbIoException implements Exception {
  const UsbIoException(this.message);
  final String message;
  @override
  String toString() => message;
}

/// 一个已打开的 USB 接口。ADB 接口上每个数据事件是一条完整的 ADB 消息，
/// fastboot 接口上每个数据事件是一个应答包
class UsbChannel {
  UsbChannel._(this.handle);

  final int handle;
  final StreamController<Uint8List> _input = StreamController<Uint8List>();
  final Completer<String?> _closed = Completer<String?>();

  Stream<Uint8List> get input => _input.stream;

  /// 连接关闭时完成，值为错误信息（主动关闭时为 null）
  Future<String?> get closed => _closed.future;
  bool get isClosed => _closed.isCompleted;

  void _onClosed(String? error) {
    if (_closed.isCompleted) {
      return;
    }
    UsbTransport._channels.remove(handle);
    _closed.complete(error);
    _input.close();
  }

  /// 写入数据，写完后返回
  Future<void> write(Uint8List data) async {
    if (isClosed) {
      throw const UsbIoException('USB connection is closed');
    }
    try {
      await UsbTransport._methods.invokeMethod<void>(
          'write', <String, Object>{'handle': handle, 'data': data});
    } on PlatformException catch (e) {
      throw UsbIoException(e.message ?? e.code);
    }
  }

  Future<void> close() async {
    if (isClosed) {
      return;
    }
    try {
      await UsbTransport._methods
          .invokeMethod<void>('close', <String, Object>{'handle': handle});
    } catch (_) {}
    _onClosed(null);
  }
}
