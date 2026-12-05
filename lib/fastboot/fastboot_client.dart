import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import '../usb/usb_transport.dart';
import 'sparse_image.dart';

class FastbootException implements Exception {
  const FastbootException(this.message);
  final String message;
  @override
  String toString() => message;
}

/// 进程内的 fastboot 客户端（macOS USB），模拟 fastboot 命令行的输出格式。
///
/// Mac App Store 版不打包 fastboot 可执行文件，刷机工具页使用这里的实现。
/// 支持：devices、getvar、flash（含 A/B 槽位、逻辑分区与超过下载上限的镜像自动拆分）、
/// --disable-verity / --disable-verification、--set-active、reboot。
class FastbootClient {
  /// 执行一条 fastboot 命令行。[onOutput] 实时接收输出（fastboot 的进度信息写在 stderr）
  static Future<ProcessResult> run(
    List<String> rawArgs, {
    void Function(String text)? onOutput,
  }) async {
    final StringBuffer stdout = StringBuffer();
    final StringBuffer stderr = StringBuffer();
    // 实时输出按整行回传（「Sending ...」与其后的「OKAY」合为一行）
    final StringBuffer pending = StringBuffer();
    void emit(String text) {
      if (onOutput == null) {
        return;
      }
      pending.write(text);
      final String buffered = pending.toString();
      final int newline = buffered.lastIndexOf('\n');
      if (newline >= 0) {
        onOutput(buffered.substring(0, newline + 1));
        pending
          ..clear()
          ..write(buffered.substring(newline + 1));
      }
    }

    void out(String text) {
      stdout.write(text);
      emit(text);
    }

    void err(String text) {
      stderr.write(text);
      emit(text);
    }

    final List<String> args = List<String>.of(rawArgs);
    String? serial;
    bool disableVerity = false;
    bool disableVerification = false;
    String? setActive;
    final List<String> positional = <String>[];
    while (args.isNotEmpty) {
      final String arg = args.removeAt(0);
      if (arg == '-s' && args.isNotEmpty) {
        serial = args.removeAt(0);
      } else if (arg == '--disable-verity') {
        disableVerity = true;
      } else if (arg == '--disable-verification') {
        disableVerification = true;
      } else if (arg.startsWith('--set-active')) {
        final int eq = arg.indexOf('=');
        setActive = eq >= 0 ? arg.substring(eq + 1) : '';
      } else {
        positional.add(arg);
      }
    }

    if (positional.isNotEmpty && positional.first == 'devices') {
      for (final UsbInterfaceInfo info in await _list()) {
        out('${_serialOf(info)}\tfastboot\n');
      }
      return ProcessResult(0, 0, stdout.toString(), stderr.toString());
    }
    if (positional.isEmpty && setActive == null) {
      err('fastboot: usage: no command\n');
      return ProcessResult(0, 1, stdout.toString(), stderr.toString());
    }

    final Stopwatch total = Stopwatch()..start();
    _FastbootDevice? device;
    try {
      device = await _FastbootDevice.open(serial, onInfo: err);
      if (positional.isNotEmpty) {
        final String command = positional.removeAt(0);
        switch (command) {
          case 'getvar':
            if (positional.isEmpty) {
              throw const FastbootException('getvar requires an argument');
            }
            final String name = positional.first;
            final String value = await device.getVar(name);
            err('$name: $value\n');
          case 'flash':
            if (positional.length < 2) {
              throw const FastbootException(
                  'flash requires a partition and an image file');
            }
            await _flash(device, positional[0], File(positional[1]),
                disableVerity: disableVerity,
                disableVerification: disableVerification,
                log: err);
          case 'reboot':
            final String target = positional.isEmpty ? '' : positional.first;
            err('Rebooting${target.isEmpty ? '' : ' into $target'}');
            await device.command(target.isEmpty ? 'reboot' : 'reboot-$target',
                allowDisconnect: true);
            err('\n');
          default:
            throw FastbootException('unsupported command: $command');
        }
      }
      if (setActive != null) {
        String slot = setActive;
        if (slot.isEmpty) {
          slot = (await device.getVar('current-slot')) == 'a' ? 'b' : 'a';
        }
        slot = slot.startsWith('_') ? slot.substring(1) : slot;
        await _step(err, "Setting current slot to '$slot'",
            () => device!.command('set_active:$slot'));
      }
      err('Finished. Total time: ${_seconds(total.elapsed)}s\n');
      return ProcessResult(0, 0, stdout.toString(), stderr.toString());
    } on FastbootException catch (e) {
      err('fastboot: error: ${e.message}\n');
      return ProcessResult(0, 1, stdout.toString(), stderr.toString());
    } on UsbBusyException catch (e) {
      err('fastboot: error: ${e.message}\n');
      return ProcessResult(0, 1, stdout.toString(), stderr.toString());
    } on UsbIoException catch (e) {
      err('fastboot: error: ${e.message}\n');
      return ProcessResult(0, 1, stdout.toString(), stderr.toString());
    } on FileSystemException catch (e) {
      err('fastboot: error: ${e.message}: ${e.path ?? ''}\n');
      return ProcessResult(0, 1, stdout.toString(), stderr.toString());
    } finally {
      await device?.close();
    }
  }

  static Future<List<UsbInterfaceInfo>> _list() async {
    try {
      return await UsbTransport.list(UsbProtocol.fastboot);
    } catch (_) {
      return <UsbInterfaceInfo>[];
    }
  }

  static String _serialOf(UsbInterfaceInfo info) =>
      info.serial.isNotEmpty ? info.serial : 'usb-${info.id}';

  static String _seconds(Duration d) =>
      (d.inMicroseconds / 1e6).toStringAsFixed(3);

  /// 输出一行与 fastboot 相同格式的步骤：`Writing 'boot_a'   OKAY [  0.123s]`
  static Future<T> _step<T>(void Function(String) log, String label,
      Future<T> Function() action) async {
    log(label.padRight(40));
    final Stopwatch watch = Stopwatch()..start();
    try {
      final T result = await action();
      log('OKAY [${_seconds(watch.elapsed).padLeft(7)}s]\n');
      return result;
    } on FastbootException {
      log('FAILED\n');
      rethrow;
    }
  }

  static Future<void> _flash(
    _FastbootDevice device,
    String partition,
    File image, {
    required bool disableVerity,
    required bool disableVerification,
    required void Function(String) log,
  }) async {
    if (!image.existsSync()) {
      throw FastbootException("cannot load '${image.path}': No such file");
    }

    // 与 fastboot 一致：has-slot 的分区刷到当前槽位
    String target = partition;
    if (!RegExp(r'_[ab]$').hasMatch(partition) &&
        (await device.getVarOrEmpty('has-slot:$partition')) == 'yes') {
      String slot = await device.getVarOrEmpty('current-slot');
      slot = slot.startsWith('_') ? slot.substring(1) : slot;
      if (slot.isNotEmpty) {
        target = '${partition}_$slot';
      }
    }

    final SparseSource source;
    final bool patchVbmeta = (disableVerity || disableVerification) &&
        partition.startsWith('vbmeta');
    if (patchVbmeta) {
      final Uint8List bytes = await image.readAsBytes();
      _patchVbmeta(bytes,
          disableVerity: disableVerity,
          disableVerification: disableVerification);
      source = SparseSource.memory(bytes);
    } else {
      source = await SparseSource.open(image);
    }

    try {
      // 逻辑分区（fastbootd 中）需要先调整到镜像大小
      if ((await device.getVarOrEmpty('is-logical:$target')) == 'yes') {
        await _step(log, "Resizing '$target'",
            () => device.command('resize-logical-partition:$target:${source.expandedSize}'));
      }

      final int maxDownload = await device.maxDownloadSize();
      final List<SparsePiece> pieces = source.split(maxDownload);
      for (int i = 0; i < pieces.length; i++) {
        final SparsePiece piece = pieces[i];
        final String kb = '${piece.length ~/ 1024} KB';
        final String label = pieces.length == 1 && !piece.isSparse
            ? "Sending '$target' ($kb)"
            : "Sending sparse '$target' ${i + 1}/${pieces.length} ($kb)";
        await _step(log, label, () => device.download(piece));
        await _step(log, "Writing '$target'", () => device.command('flash:$target'));
      }
    } finally {
      await source.close();
    }
  }

  /// 与 fastboot --disable-verity / --disable-verification 相同：修改 vbmeta 头部的 flags
  static void _patchVbmeta(Uint8List bytes,
      {required bool disableVerity, required bool disableVerification}) {
    if (bytes.length < 128 ||
        ascii.decode(bytes.sublist(0, 4), allowInvalid: true) != 'AVB0') {
      throw const FastbootException('the image is not a valid vbmeta image');
    }
    final ByteData view = ByteData.sublistView(bytes);
    int flags = view.getUint32(120, Endian.big);
    if (disableVerity) {
      flags |= 0x01;
    }
    if (disableVerification) {
      flags |= 0x02;
    }
    view.setUint32(120, flags, Endian.big);
  }
}

/// 一个打开的 fastboot 设备
class _FastbootDevice {
  _FastbootDevice._(this._channel, this._onInfo) {
    _subscription =
        _channel.input.listen(_packets.add, onDone: _packets.close);
  }

  final UsbChannel _channel;
  final void Function(String) _onInfo;
  final _PacketQueue _packets = _PacketQueue();
  late final StreamSubscription<Uint8List> _subscription;

  static Future<_FastbootDevice> open(String? serial,
      {required void Function(String) onInfo}) async {
    final List<UsbInterfaceInfo> devices =
        await UsbTransport.list(UsbProtocol.fastboot);
    final List<UsbInterfaceInfo> matches = serial == null
        ? devices
        : devices
            .where((UsbInterfaceInfo d) => FastbootClient._serialOf(d) == serial)
            .toList();
    if (matches.isEmpty) {
      throw const FastbootException('no devices found');
    }
    if (matches.length > 1) {
      throw const FastbootException('more than one device');
    }
    final UsbChannel channel =
        await UsbTransport.open(matches.first.id, UsbProtocol.fastboot);
    return _FastbootDevice._(channel, onInfo);
  }

  Future<void> close() async {
    await _subscription.cancel();
    await _channel.close();
  }

  Future<String> getVar(String name) => command('getvar:$name');

  /// 读取变量，失败（设备不支持）时返回空字符串
  Future<String> getVarOrEmpty(String name) async {
    try {
      return await getVar(name);
    } on FastbootException {
      return '';
    }
  }

  Future<int> maxDownloadSize() async {
    final String raw = (await getVarOrEmpty('max-download-size')).trim();
    final int? value = raw.startsWith('0x') || raw.startsWith('0X')
        ? int.tryParse(raw.substring(2), radix: 16)
        : int.tryParse(raw);
    // 与 fastboot 一致：未提供时按 512 MB 处理
    return value == null || value <= 0 ? 512 * 1024 * 1024 : value;
  }

  /// 发送命令并等待 OKAY，返回 OKAY 后的内容；DATA 应答返回其长度（十六进制）
  Future<String> command(String command,
      {bool expectData = false, bool allowDisconnect = false}) async {
    await _channel.write(Uint8List.fromList(ascii.encode(command)));
    return _readResponse(expectData: expectData, allowDisconnect: allowDisconnect);
  }

  Future<String> _readResponse(
      {bool expectData = false, bool allowDisconnect = false}) async {
    while (true) {
      final Uint8List? packet = await _packets.next();
      if (packet == null) {
        if (allowDisconnect) {
          return '';
        }
        throw FastbootException(
            (await _channel.closed) ?? 'device disconnected');
      }
      final String text = latin1.decode(packet);
      final String status = text.length >= 4 ? text.substring(0, 4) : text;
      final String rest = text.length > 4 ? text.substring(4) : '';
      switch (status) {
        case 'OKAY':
          return rest;
        case 'FAIL':
          throw FastbootException('remote: \'$rest\'');
        case 'INFO':
          _onInfo('(bootloader) $rest\n');
        case 'TEXT':
          _onInfo(rest);
        case 'DATA':
          if (expectData) {
            return rest;
          }
          throw const FastbootException('unexpected DATA response');
        default:
          throw FastbootException('unknown response: $text');
      }
    }
  }

  /// download: 命令 + 数据传输
  Future<void> download(SparsePiece piece) async {
    final String size = piece.length.toRadixString(16).padLeft(8, '0');
    final String accepted = await command('download:$size', expectData: true);
    final int? acceptedSize = int.tryParse(accepted, radix: 16);
    if (acceptedSize != null && acceptedSize != piece.length) {
      throw FastbootException(
          'device accepted $acceptedSize bytes instead of ${piece.length}');
    }
    await for (final Uint8List chunk in piece.read()) {
      await _channel.write(chunk);
    }
    await _readResponse();
  }
}

/// 按到达顺序缓存 fastboot 应答包
class _PacketQueue {
  final List<Uint8List> _queue = <Uint8List>[];
  Completer<void>? _waiter;
  bool _closed = false;

  void add(Uint8List packet) {
    _queue.add(packet);
    _waiter?.complete();
    _waiter = null;
  }

  void close() {
    _closed = true;
    _waiter?.complete();
    _waiter = null;
  }

  Future<Uint8List?> next() async {
    while (_queue.isEmpty) {
      if (_closed) {
        return null;
      }
      _waiter ??= Completer<void>();
      await _waiter!.future;
    }
    return _queue.removeAt(0);
  }
}
