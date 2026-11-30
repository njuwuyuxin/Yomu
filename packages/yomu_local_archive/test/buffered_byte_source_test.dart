import 'dart:typed_data';

import 'package:test/test.dart';
import 'package:yomu_local_archive/yomu_local_archive.dart';

import 'support/zip_builder.dart';

final class _CountingMemoryByteSource implements RandomAccessByteSource {
  _CountingMemoryByteSource(this._data);

  final Uint8List _data;
  int lengthCalls = 0;
  int readCalls = 0;
  int totalBytesRead = 0;
  bool closed = false;
  final List<({int offset, int count})> history = <({int offset, int count})>[];

  @override
  Future<int> length() async {
    lengthCalls++;
    return _data.length;
  }

  @override
  Future<Uint8List> readRange(int offset, int count) async {
    readCalls++;
    history.add((offset: offset, count: count));
    if (offset >= _data.length || count <= 0) return Uint8List(0);
    final end = (offset + count).clamp(offset, _data.length);
    final slice = Uint8List.sublistView(_data, offset, end);
    totalBytesRead += slice.length;
    return Uint8List.fromList(slice);
  }

  @override
  Future<void> close() async {
    closed = true;
  }
}

Uint8List _fakePngBytes(int size) {
  final out = Uint8List(size);
  // PNG magic + minimal IHDR chunk (800x1200)
  out.setRange(0, 8, const <int>[137, 80, 78, 71, 13, 10, 26, 10]);
  final view = ByteData.sublistView(out);
  view.setUint32(8, 13, Endian.big);
  out.setRange(12, 16, 'IHDR'.codeUnits);
  view.setUint32(16, 800, Endian.big);
  view.setUint32(20, 1200, Endian.big);
  for (var i = 29; i < size; i++) {
    out[i] = i & 0xFF;
  }
  return out;
}

void main() {
  group('BufferedRangeByteSource', () {
    test('单块内多次小读仅触发一次底层 readRange', () async {
      final data = Uint8List.fromList(
        List<int>.generate(1000, (i) => i & 0xFF),
      );
      final inner = _CountingMemoryByteSource(data);
      final source = BufferedRangeByteSource(inner, chunkSize: 256);

      final a = await source.readRange(0, 30);
      final b = await source.readRange(30, 100);
      final c = await source.readRange(200, 56);

      expect(a, data.sublist(0, 30));
      expect(b, data.sublist(30, 130));
      expect(c, data.sublist(200, 256));
      expect(inner.readCalls, 1);
      expect(inner.lengthCalls, 1);
    });

    test('跨多个未缓存块的连续读合并为单次底层请求', () async {
      final data = Uint8List.fromList(
        List<int>.generate(2048, (i) => (i * 7) & 0xFF),
      );
      final inner = _CountingMemoryByteSource(data);
      final source = BufferedRangeByteSource(inner, chunkSize: 256);

      final slice = await source.readRange(100, 900);
      expect(slice, data.sublist(100, 1000));
      expect(inner.readCalls, 1);
      expect(inner.history.single, (offset: 0, count: 1024));

      // 再次读已缓存块内任意子区间应为 0 次底层请求。
      final cached = await source.readRange(512, 128);
      expect(cached, data.sublist(512, 640));
      expect(inner.readCalls, 1);
    });

    test('LRU 块上限淘汰最久未用块', () async {
      final data = Uint8List.fromList(
        List<int>.generate(1024, (i) => i & 0xFF),
      );
      final inner = _CountingMemoryByteSource(data);
      final source = BufferedRangeByteSource(
        inner,
        chunkSize: 128,
        maxCachedChunks: 2,
      );

      await source.readRange(0, 10); // load chunk 0
      await source.readRange(128, 10); // load chunk 1
      await source.readRange(0, 10); // touch chunk 0 (chunk 1 becomes oldest)
      await source.readRange(256, 10); // load chunk 2, evicts chunk 1
      expect(inner.readCalls, 3);

      // chunk 0 仍在缓存
      await source.readRange(5, 10);
      expect(inner.readCalls, 3);

      // chunk 1 已被淘汰，重读触发第 4 次请求
      await source.readRange(130, 10);
      expect(inner.readCalls, 4);
    });

    test('边界条件：count=0、越界、尾部截断、负参、关闭后抛异常', () async {
      final data = Uint8List.fromList(<int>[1, 2, 3, 4, 5]);
      final inner = _CountingMemoryByteSource(data);
      final source = BufferedRangeByteSource(inner, chunkSize: 4);

      expect(await source.readRange(0, 0), isEmpty);
      expect(await source.readRange(5, 10), isEmpty);
      expect(await source.readRange(100, 10), isEmpty);
      expect(await source.readRange(3, 50), Uint8List.fromList(<int>[4, 5]));
      await expectLater(source.readRange(-1, 2), throwsArgumentError);
      await expectLater(source.readRange(0, -1), throwsArgumentError);

      await source.close();
      expect(inner.closed, isTrue);
      await expectLater(
        source.readRange(0, 1),
        throwsA(isA<ArchiveException>()),
      );
      await expectLater(source.length(), throwsA(isA<ArchiveException>()));
    });

    test('并发读取相同块合并为单次底层请求且结果一致', () async {
      final data = Uint8List.fromList(
        List<int>.generate(1024, (i) => i & 0xFF),
      );
      final inner = _CountingMemoryByteSource(data);
      final source = BufferedRangeByteSource(inner, chunkSize: 256);

      final results = await Future.wait<Uint8List>(<Future<Uint8List>>[
        source.readRange(10, 50),
        source.readRange(20, 80),
        source.readRange(100, 100),
      ]);

      expect(results[0], data.sublist(10, 60));
      expect(results[1], data.sublist(20, 100));
      expect(results[2], data.sublist(100, 200));
      expect(inner.readCalls, 1);
    });

    test('与 ZipComicReader 配合显著降低网络往返次数', () async {
      final page1 = _fakePngBytes(20 * 1024);
      final page2 = _fakePngBytes(25 * 1024);
      final page3 = _fakePngBytes(30 * 1024);
      final zipBytes = buildTestZip(<TestZipEntrySpec>[
        TestZipEntrySpec(name: '001.png', data: page1),
        TestZipEntrySpec(name: '002.png', data: page2),
        TestZipEntrySpec(name: '003.png', data: page3),
      ]);

      final unbuffered = _CountingMemoryByteSource(zipBytes);
      final plainReader = await ZipComicReader.open(
        unbuffered,
        sniffDimensions: false,
      );
      expect(await plainReader.readPage(1), page1);
      expect(await plainReader.readPage(2), page2);
      expect(await plainReader.readPage(3), page3);
      await plainReader.close();

      final bufferedInner = _CountingMemoryByteSource(zipBytes);
      final bufferedReader = await ZipComicReader.open(
        BufferedRangeByteSource(bufferedInner),
        sniffDimensions: false,
      );
      expect(await bufferedReader.readPage(1), page1);
      expect(await bufferedReader.readPage(2), page2);
      expect(await bufferedReader.readPage(3), page3);
      await bufferedReader.close();

      expect(bufferedInner.readCalls, lessThan(unbuffered.readCalls));
      expect(bufferedInner.readCalls, lessThanOrEqualTo(2));
    });
  });
}
