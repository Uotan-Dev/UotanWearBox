import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:watch_assistant/fastboot/sparse_image.dart';

/// 模拟设备写入 sparse 镜像：把每段依次应用到同一块「分区」上
Uint8List _apply(List<Uint8List> pieces, int partitionSize) {
  final Uint8List partition = Uint8List(partitionSize);
  for (final Uint8List piece in pieces) {
    final ByteData h = ByteData.sublistView(piece);
    expect(h.getUint32(0, Endian.little), 0xed26ff3a);
    final int blockSize = h.getUint32(12, Endian.little);
    final int totalBlocks = h.getUint32(16, Endian.little);
    final int chunks = h.getUint32(20, Endian.little);
    int offset = h.getUint16(8, Endian.little);
    int block = 0;
    for (int i = 0; i < chunks; i++) {
      final int type = h.getUint16(offset, Endian.little);
      final int blocks = h.getUint32(offset + 4, Endian.little);
      final int total = h.getUint32(offset + 8, Endian.little);
      final int data = offset + 12;
      final int start = block * blockSize;
      final int length = blocks * blockSize;
      if (type == 0xcac1) {
        expect(total, 12 + length);
        partition.setRange(start, start + length, piece, data);
      } else if (type == 0xcac2) {
        for (int p = start; p < start + length; p += 4) {
          partition.setRange(p, p + 4, piece, data);
        }
      } else {
        expect(type, 0xcac3);
      }
      block += blocks;
      offset += total;
    }
    expect(block, totalBlocks, reason: 'chunks must cover the whole partition');
    expect(offset, piece.length);
  }
  return partition;
}

Future<List<Uint8List>> _collect(List<SparsePiece> pieces, int max) async {
  final List<Uint8List> out = <Uint8List>[];
  for (final SparsePiece piece in pieces) {
    final BytesBuilder b = BytesBuilder();
    await for (final Uint8List chunk in piece.read()) {
      b.add(chunk);
    }
    final Uint8List bytes = b.takeBytes();
    expect(bytes.length, piece.length);
    expect(bytes.length, lessThanOrEqualTo(max));
    out.add(bytes);
  }
  return out;
}

void main() {
  late Directory dir;
  setUp(() => dir = Directory.systemTemp.createTempSync('sparse_test'));
  tearDown(() => dir.deleteSync(recursive: true));

  test('small raw image is sent as-is', () async {
    final File f = File('${dir.path}/small.img')
      ..writeAsBytesSync(List<int>.generate(10000, (int i) => i & 0xff));
    final SparseSource src = await SparseSource.open(f);
    final List<SparsePiece> pieces = src.split(1 << 20);
    expect(pieces, hasLength(1));
    expect(pieces.single.isSparse, isFalse);
    final List<Uint8List> data = await _collect(pieces, 1 << 20);
    expect(data.single, f.readAsBytesSync());
    await src.close();
  });

  test('large raw image is split into sparse pieces', () async {
    final Random r = Random(1);
    final Uint8List image = Uint8List.fromList(
        List<int>.generate(4096 * 700 + 123, (_) => r.nextInt(256)));
    final File f = File('${dir.path}/raw.img')..writeAsBytesSync(image);
    final SparseSource src = await SparseSource.open(f);
    const int max = 1024 * 1024;
    final List<SparsePiece> pieces = src.split(max);
    expect(pieces.length, greaterThan(2));
    final Uint8List written =
        _apply(await _collect(pieces, max), src.expandedSize + 4096);
    expect(written.sublist(0, image.length), image);
    await src.close();
  });

  test('large sparse image is resplit', () async {
    // 构造 sparse：RAW 300 块、FILL 200 块、DONT_CARE 100 块、RAW 250 块、CRC
    const int bs = 4096;
    final Random r = Random(2);
    final Uint8List raw1 =
        Uint8List.fromList(List<int>.generate(300 * bs, (_) => r.nextInt(256)));
    final Uint8List raw2 =
        Uint8List.fromList(List<int>.generate(250 * bs, (_) => r.nextInt(256)));
    final BytesBuilder b = BytesBuilder();
    final ByteData header = ByteData(28)
      ..setUint32(0, 0xed26ff3a, Endian.little)
      ..setUint16(4, 1, Endian.little)
      ..setUint16(8, 28, Endian.little)
      ..setUint16(10, 12, Endian.little)
      ..setUint32(12, bs, Endian.little)
      ..setUint32(16, 850, Endian.little)
      ..setUint32(20, 5, Endian.little);
    b.add(header.buffer.asUint8List());
    void chunk(int type, int blocks, List<int> data) {
      final ByteData c = ByteData(12)
        ..setUint16(0, type, Endian.little)
        ..setUint32(4, blocks, Endian.little)
        ..setUint32(8, 12 + data.length, Endian.little);
      b
        ..add(c.buffer.asUint8List())
        ..add(data);
    }

    chunk(0xcac1, 300, raw1);
    chunk(0xcac2, 200, <int>[1, 2, 3, 4]);
    chunk(0xcac3, 100, <int>[]);
    chunk(0xcac1, 250, raw2);
    chunk(0xcac4, 0, <int>[0, 0, 0, 0]);
    final File f = File('${dir.path}/sparse.img')..writeAsBytesSync(b.takeBytes());

    final SparseSource src = await SparseSource.open(f);
    expect(src.expandedSize, 850 * bs);
    const int max = 1024 * 1024;
    final List<SparsePiece> pieces = src.split(max);
    final Uint8List written = _apply(await _collect(pieces, max), 850 * bs);
    expect(written.sublist(0, 300 * bs), raw1);
    for (int p = 300 * bs; p < 500 * bs; p += 4) {
      expect(written.sublist(p, p + 4), <int>[1, 2, 3, 4]);
    }
    expect(written.sublist(600 * bs, 850 * bs), raw2);
    await src.close();
  });
}
