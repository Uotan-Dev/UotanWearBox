import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

/// Android sparse 镜像（libsparse 格式）的读取与拆分。
///
/// 设备一次能接收的数据有上限（max-download-size）。与 fastboot 一致：超过上限的镜像
/// （普通镜像或 sparse 镜像）拆分为多个 sparse 镜像依次发送，每个都覆盖整个分区，
/// 不属于本段的区域用 DONT_CARE 块跳过。
class SparseSource {
  SparseSource._(this._reader, this._fileLength, this._sparse, this._blockSize,
      this._totalBlocks, this._chunks);

  static const int _magic = 0xed26ff3a;
  static const int _fileHeaderSize = 28;
  static const int _chunkHeaderSize = 12;
  static const int _typeRaw = 0xcac1;
  static const int _typeFill = 0xcac2;
  static const int _typeDontCare = 0xcac3;
  static const int _typeCrc = 0xcac4;
  static const int _defaultBlockSize = 4096;

  final _ByteReader _reader;
  final int _fileLength;
  final bool _sparse;
  final int _blockSize;
  final int _totalBlocks;
  final List<_Chunk> _chunks;

  /// 写入分区后的实际大小（逻辑分区需按此调整大小）
  int get expandedSize => _sparse ? _totalBlocks * _blockSize : _fileLength;

  static SparseSource memory(Uint8List bytes) =>
      _build(_MemoryReader(bytes), bytes.length, null);

  static Future<SparseSource> open(File file) async {
    final RandomAccessFile raf = await file.open();
    final int length = await raf.length();
    final _FileReader reader = _FileReader(raf, length);
    Uint8List? header;
    if (length >= _fileHeaderSize) {
      header = await reader.read(0, _fileHeaderSize);
    }
    return _buildAsync(reader, length, header);
  }

  static SparseSource _build(_ByteReader reader, int length, Uint8List? _) {
    final int blocks = (length + _defaultBlockSize - 1) ~/ _defaultBlockSize;
    return SparseSource._(reader, length, false, _defaultBlockSize, blocks,
        <_Chunk>[_Chunk.raw(0, blocks, 0)]);
  }

  static Future<SparseSource> _buildAsync(
      _ByteReader reader, int length, Uint8List? header) async {
    if (header == null ||
        ByteData.sublistView(header).getUint32(0, Endian.little) != _magic) {
      return _build(reader, length, null);
    }
    final ByteData h = ByteData.sublistView(header);
    final int fileHeaderSize = h.getUint16(8, Endian.little);
    final int chunkHeaderSize = h.getUint16(10, Endian.little);
    final int blockSize = h.getUint32(12, Endian.little);
    final int totalBlocks = h.getUint32(16, Endian.little);
    final int totalChunks = h.getUint32(20, Endian.little);
    if (blockSize == 0 || blockSize % 4 != 0) {
      throw const FileSystemException('invalid sparse image');
    }

    final List<_Chunk> chunks = <_Chunk>[];
    int offset = fileHeaderSize;
    int block = 0;
    for (int i = 0; i < totalChunks; i++) {
      final ByteData c =
          ByteData.sublistView(await reader.read(offset, chunkHeaderSize));
      final int type = c.getUint16(0, Endian.little);
      final int chunkBlocks = c.getUint32(4, Endian.little);
      final int totalSize = c.getUint32(8, Endian.little);
      final int dataOffset = offset + chunkHeaderSize;
      switch (type) {
        case _typeRaw:
          chunks.add(_Chunk.raw(block, chunkBlocks, dataOffset));
        case _typeFill:
          chunks.add(_Chunk.fill(
              block, chunkBlocks, await reader.read(dataOffset, 4)));
        case _typeDontCare:
        case _typeCrc:
          break;
        default:
          throw const FileSystemException('invalid sparse image chunk');
      }
      if (type != _typeCrc) {
        block += chunkBlocks;
      }
      offset += totalSize;
    }
    return SparseSource._(
        reader, length, true, blockSize, totalBlocks, chunks);
  }

  int _dataLength(_Chunk c) =>
      c.type == _typeRaw ? c.blocks * _blockSize : (c.type == _typeFill ? 4 : 0);

  /// 按设备的下载上限拆分；不超过上限时原样发送整个文件
  List<SparsePiece> split(int maxDownload) {
    if (_fileLength <= maxDownload) {
      return <SparsePiece>[
        SparsePiece._(_fileLength, _sparse, () => _reader.stream(0, _fileLength)),
      ];
    }

    // 预留文件头与首尾两个 DONT_CARE 块头
    final int budget = maxDownload - _fileHeaderSize - 2 * _chunkHeaderSize;
    if (budget < _chunkHeaderSize + _blockSize) {
      throw const FileSystemException('max-download-size is too small');
    }
    final List<List<_Chunk>> groups = <List<_Chunk>>[];
    List<_Chunk> current = <_Chunk>[];
    int used = 0;

    int costOf(_Chunk c) {
      int cost = _chunkHeaderSize + _dataLength(c);
      // 与前一个块之间有空隙时需要插入 DONT_CARE 块
      if (current.isNotEmpty && current.last.end < c.start) {
        cost += _chunkHeaderSize;
      }
      return cost;
    }

    void flush() {
      if (current.isNotEmpty) {
        groups.add(current);
        current = <_Chunk>[];
        used = 0;
      }
    }

    for (_Chunk? chunk in _chunks) {
      while (chunk != null) {
        final int cost = costOf(chunk);
        if (used + cost <= budget) {
          current.add(chunk);
          used += cost;
          chunk = null;
          continue;
        }
        if (chunk.type == _typeRaw) {
          final int gap = cost - _chunkHeaderSize - _dataLength(chunk);
          final int fit =
              (budget - used - gap - _chunkHeaderSize) ~/ _blockSize;
          if (fit > 0) {
            current.add(_Chunk.raw(chunk.start, fit, chunk.dataOffset));
            chunk = _Chunk.raw(chunk.start + fit, chunk.blocks - fit,
                chunk.dataOffset + fit * _blockSize);
          }
        }
        if (current.isEmpty) {
          throw const FileSystemException('sparse chunk too large');
        }
        flush();
      }
    }
    flush();

    return <SparsePiece>[
      for (final List<_Chunk> group in groups) _piece(group),
    ];
  }

  SparsePiece _piece(List<_Chunk> group) {
    // 生成：文件头 + [DONT_CARE] + 块（块间空隙用 DONT_CARE 填充）+ [DONT_CARE 到分区末尾]
    final List<_Chunk> layout = <_Chunk>[];
    int block = 0;
    for (final _Chunk c in group) {
      if (c.start > block) {
        layout.add(_Chunk.skip(block, c.start - block));
      }
      layout.add(c);
      block = c.end;
    }
    if (block < _totalBlocks) {
      layout.add(_Chunk.skip(block, _totalBlocks - block));
    }
    int length = _fileHeaderSize;
    for (final _Chunk c in layout) {
      length += _chunkHeaderSize + _dataLength(c);
    }

    Stream<Uint8List> read() async* {
      final _Batcher out = _Batcher();
      final ByteData header = ByteData(_fileHeaderSize)
        ..setUint32(0, _magic, Endian.little)
        ..setUint16(4, 1, Endian.little)
        ..setUint16(6, 0, Endian.little)
        ..setUint16(8, _fileHeaderSize, Endian.little)
        ..setUint16(10, _chunkHeaderSize, Endian.little)
        ..setUint32(12, _blockSize, Endian.little)
        ..setUint32(16, _totalBlocks, Endian.little)
        ..setUint32(20, layout.length, Endian.little)
        ..setUint32(24, 0, Endian.little);
      out.add(header.buffer.asUint8List());
      for (final _Chunk c in layout) {
        final ByteData ch = ByteData(_chunkHeaderSize)
          ..setUint16(0, c.type, Endian.little)
          ..setUint16(2, 0, Endian.little)
          ..setUint32(4, c.blocks, Endian.little)
          ..setUint32(8, _chunkHeaderSize + _dataLength(c), Endian.little);
        out.add(ch.buffer.asUint8List());
        if (c.type == _typeFill) {
          out.add(c.fill!);
        } else if (c.type == _typeRaw) {
          await for (final Uint8List data
              in _reader.stream(c.dataOffset, c.blocks * _blockSize)) {
            final Uint8List? ready = out.add(data);
            if (ready != null) {
              yield ready;
            }
          }
        }
        final Uint8List? ready = out.take(onlyIfFull: true);
        if (ready != null) {
          yield ready;
        }
      }
      final Uint8List? rest = out.take();
      if (rest != null) {
        yield rest;
      }
    }

    return SparsePiece._(length, true, read);
  }

  Future<void> close() => _reader.close();
}

/// 一次 download: 发送的数据
class SparsePiece {
  SparsePiece._(this.length, this.isSparse, this._read);

  final int length;
  final bool isSparse;
  final Stream<Uint8List> Function() _read;

  /// 按约 1 MB 的块读取
  Stream<Uint8List> read() => _read();
}

class _Chunk {
  _Chunk.raw(this.start, this.blocks, this.dataOffset)
      : type = SparseSource._typeRaw,
        fill = null;
  _Chunk.fill(this.start, this.blocks, this.fill)
      : type = SparseSource._typeFill,
        dataOffset = 0;
  _Chunk.skip(this.start, this.blocks)
      : type = SparseSource._typeDontCare,
        dataOffset = 0,
        fill = null;

  final int type;
  final int start;
  final int blocks;
  final int dataOffset;
  final Uint8List? fill;

  int get end => start + blocks;
}

const int _batchSize = 1024 * 1024;

/// 把零碎的小段合并为约 1 MB 的写入，减少 USB 传输次数
class _Batcher {
  final BytesBuilder _builder = BytesBuilder(copy: true);

  Uint8List? add(Uint8List data) {
    _builder.add(data);
    return take(onlyIfFull: true);
  }

  Uint8List? take({bool onlyIfFull = false}) {
    if (_builder.isEmpty || (onlyIfFull && _builder.length < _batchSize)) {
      return null;
    }
    return _builder.takeBytes();
  }
}

abstract class _ByteReader {
  Future<Uint8List> read(int offset, int length);

  /// 读取 [offset] 起 [length] 字节；超出文件末尾的部分补零（普通镜像按块对齐时）
  Stream<Uint8List> stream(int offset, int length) async* {
    int position = offset;
    final int end = offset + length;
    while (position < end) {
      final int n = end - position < _batchSize ? end - position : _batchSize;
      yield await read(position, n);
      position += n;
    }
  }

  Future<void> close();
}

class _FileReader extends _ByteReader {
  _FileReader(this._file, this._length);

  final RandomAccessFile _file;
  final int _length;

  @override
  Future<Uint8List> read(int offset, int length) async {
    final Uint8List out = Uint8List(length);
    if (offset < _length) {
      await _file.setPosition(offset);
      final int available = _length - offset < length ? _length - offset : length;
      await _file.readInto(out, 0, available);
    }
    return out;
  }

  @override
  Future<void> close() => _file.close();
}

class _MemoryReader extends _ByteReader {
  _MemoryReader(this._bytes);

  final Uint8List _bytes;

  @override
  Future<Uint8List> read(int offset, int length) async {
    final Uint8List out = Uint8List(length);
    if (offset < _bytes.length) {
      final int end =
          offset + length < _bytes.length ? offset + length : _bytes.length;
      out.setRange(0, end - offset, _bytes, offset);
    }
    return out;
  }

  @override
  Future<void> close() async {}
}
