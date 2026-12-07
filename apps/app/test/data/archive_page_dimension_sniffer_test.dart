import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:yomu/src/data/local/archive_page_dimension_sniffer.dart';
import 'package:yomu_local_archive/yomu_local_archive.dart';

/// 构造一个只有 IHDR 头有意义的 PNG（宽高嗅探只读前 24 字节）。
Uint8List fakePng(int width, int height) {
  final bytes = Uint8List(64);
  bytes.setRange(0, 8, <int>[0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]);
  bytes.setRange(12, 16, <int>[0x49, 0x48, 0x44, 0x52]);
  ByteData.sublistView(bytes)
    ..setUint32(16, width)
    ..setUint32(20, height);
  return bytes;
}

ArchivePageEntry entry(int number, {int? width, int? height}) =>
    ArchivePageEntry(
      number: number,
      entryName: '$number.png',
      uncompressedSize: 1024,
      width: width,
      height: height,
    );

void main() {
  group('ArchivePageDimensionSniffer', () {
    test('全部已知尺寸时不读任何页', () async {
      var reads = 0;
      final entries = <ArchivePageEntry>[
        entry(1, width: 800, height: 1200),
        entry(2, width: 1800, height: 1200),
      ];
      final filled = await ArchivePageDimensionSniffer(
        readPageBytes: (int page) async {
          reads++;
          return fakePng(1, 1);
        },
      ).fill(entries);
      expect(reads, 0);
      expect(identical(filled, entries), isTrue);
      expect(filled[1].width, 1800);
    });

    test('空页表原样返回', () async {
      final entries = <ArchivePageEntry>[];
      final filled = await ArchivePageDimensionSniffer(
        readPageBytes: (int page) async => fakePng(1, 1),
      ).fill(entries);
      expect(filled, isEmpty);
    });

    test('只补未知尺寸的页，并保留其余字段', () async {
      final reads = <int>[];
      final entries = <ArchivePageEntry>[
        entry(1, width: 800, height: 1200),
        entry(2),
        entry(3, width: 800),
        entry(4, width: 1800, height: 1200),
      ];
      final filled = await ArchivePageDimensionSniffer(
        readPageBytes: (int page) async {
          reads.add(page);
          return fakePng(page == 2 ? 1800 : 900, 1200);
        },
      ).fill(entries);

      expect(reads, <int>[2, 3], reason: '只有宽高未知的页需要读');
      expect(filled[1].width, 1800);
      expect(filled[2].width, 900);
      expect(filled[1].entryName, '2.png');
      expect(filled[1].uncompressedSize, 1024);
      expect(filled[3].width, 1800, reason: '已知尺寸不被覆盖');
    });

    test('超出预算的页保持未知（由阅读时逐页嗅探兜底）', () async {
      final reads = <int>[];
      final entries = <ArchivePageEntry>[for (var i = 1; i <= 5; i++) entry(i)];
      final filled = await ArchivePageDimensionSniffer(
        budget: 2,
        readPageBytes: (int page) async {
          reads.add(page);
          return fakePng(800, 1200);
        },
      ).fill(entries);

      expect(reads, <int>[1, 2]);
      expect(filled[0].width, 800);
      expect(filled[2].width, isNull);
      expect(filled[4].width, isNull);
    });

    test('单页读取失败只让该页保持未知，不影响其他页', () async {
      final entries = <ArchivePageEntry>[entry(1), entry(2), entry(3)];
      final filled = await ArchivePageDimensionSniffer(
        readPageBytes: (int page) async {
          if (page == 2) throw StateError('missing entry');
          return fakePng(800, 1200);
        },
      ).fill(entries);

      expect(filled[0].width, 800);
      expect(filled[1].width, isNull, reason: '失败页保持未知尺寸');
      expect(filled[2].width, 800);
    });

    test('无法识别的图片格式不影响其他页', () async {
      final entries = <ArchivePageEntry>[entry(1), entry(2)];
      final filled = await ArchivePageDimensionSniffer(
        readPageBytes: (int page) async => Uint8List(8),
      ).fill(entries);
      expect(filled[0].width, isNull);
      expect(identical(filled, entries), isTrue, reason: '一页都没解析出来时不重建列表');
    });

    test('零预算时一次都不读', () async {
      var reads = 0;
      final entries = <ArchivePageEntry>[entry(1)];
      final filled = await ArchivePageDimensionSniffer(
        budget: 0,
        readPageBytes: (int page) async {
          reads++;
          return fakePng(800, 1200);
        },
      ).fill(entries);
      expect(reads, 0);
      expect(filled[0].width, isNull);
    });

    test('嗅探出的宽高能驱动宽幅合扫页判定', () async {
      final entries = <ArchivePageEntry>[entry(1), entry(2)];
      final filled = await ArchivePageDimensionSniffer(
        readPageBytes: (int page) async =>
            page == 2 ? fakePng(1800, 1200) : fakePng(800, 1200),
      ).fill(entries);
      expect(filled[1].width, 1800);
      expect(filled[1].height, 1200);
      expect(filled[1].width! / filled[1].height!, greaterThan(1.2));
    });
  });
}
