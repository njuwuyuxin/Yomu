import 'package:test/test.dart';
import 'package:yomu_reader/yomu_reader.dart';

void main() {
  group('shouldSplitTallPdfPage', () {
    test('普通页、临界值与非法尺寸不触发切分', () {
      expect(shouldSplitTallPdfPage(widthPt: 0, heightPt: 20000), isFalse);
      expect(shouldSplitTallPdfPage(widthPt: 720, heightPt: 0), isFalse);
      expect(shouldSplitTallPdfPage(widthPt: -10, heightPt: 5000), isFalse);
      expect(shouldSplitTallPdfPage(widthPt: 800, heightPt: 1200), isFalse);
      expect(shouldSplitTallPdfPage(widthPt: 1080, heightPt: 2950), isFalse);
      // 精确等于 3.0 阈值不切分
      expect(shouldSplitTallPdfPage(widthPt: 720, heightPt: 2160), isFalse);
      // 超过 3.0 触发切分
      expect(shouldSplitTallPdfPage(widthPt: 720, heightPt: 2161), isTrue);
      expect(shouldSplitTallPdfPage(widthPt: 720, heightPt: 20549), isTrue);
    });
  });

  group('computeTallPdfPageSlices', () {
    test('未超阈值或非法尺寸返回单张整页切片', () {
      final normal = computeTallPdfPageSlices(
        physicalPageNumber: 2,
        widthPt: 800,
        heightPt: 1200,
      );
      expect(normal, hasLength(1));
      expect(normal.single.isFullPage, isTrue);
      expect(normal.single.physicalPageNumber, 2);
      expect(normal.single.topPt, 0);
      expect(normal.single.bottomPt, 1200);
      expect(normal.single.clipTopFraction, 0.0);
      expect(normal.single.clipBottomFraction, 1.0);
      expect(normal.single.toEntryName(), 'page_0002.png');

      final invalid = computeTallPdfPageSlices(
        physicalPageNumber: 1,
        widthPt: 0,
        heightPt: 0,
      );
      expect(invalid, hasLength(1));
      expect(invalid.single.isFullPage, isTrue);
    });

    test('无留白带时按均衡等高切分（野兽外传特刊 #1 实测尺寸 720x20549）', () {
      final slices = computeTallPdfPageSlices(
        physicalPageNumber: 1,
        widthPt: 720,
        heightPt: 20549,
      );
      expect(slices.length, greaterThanOrEqualTo(15));
      expect(slices.length, lessThanOrEqualTo(22));
      expect(slices.first.topPt, 0);
      expect(slices.last.bottomPt, 20549);

      for (var i = 0; i < slices.length; i++) {
        final s = slices[i];
        expect(s.physicalPageNumber, 1);
        expect(s.sliceIndex, i);
        expect(s.isFullPage, isFalse);
        expect(s.sliceHeightPt, greaterThan(0));
        expect(s.sliceHeightPt / 720.0, inInclusiveRange(1.0, 2.4));
        if (i > 0) {
          expect(s.topPt, slices[i - 1].bottomPt);
        }
        final parsed = parsePdfSliceEntryName(s.toEntryName());
        expect(parsed, isNotNull);
        expect(parsed!.physicalPageNumber, 1);
        expect(parsed.topPt, s.topPt);
        expect(parsed.bottomPt, s.bottomPt);
        expect(parsed.totalHeightPt, 20549);
      }
    });

    test('存在分镜留白带时优先在宽留白中心落刀，且不残留过薄尾片', () {
      // 720x5000：理想片高 = 720 * 1.6 = 1152
      // 在 1260..1360（中心 1310）、2450..2550（中心 2500）、3700..3820（中心 3760）放置宽留白
      const gutters = <TallPageGutterBand>[
        TallPageGutterBand(startPt: 1120, endPt: 1124), // 极窄 4pt
        TallPageGutterBand(startPt: 1260, endPt: 1360), // 宽 100pt，中心 1310
        TallPageGutterBand(startPt: 2450, endPt: 2550), // 宽 100pt，中心 2500
        TallPageGutterBand(startPt: 3700, endPt: 3820), // 宽 120pt，中心 3760
      ];
      final slices = computeTallPdfPageSlices(
        physicalPageNumber: 1,
        widthPt: 720,
        heightPt: 5000,
        gutters: gutters,
      );
      expect(slices.first.topPt, 0);
      expect(slices.last.bottomPt, 5000);
      expect(slices.first.bottomPt, 1310);
      expect(slices[1].topPt, 1310);
      expect(slices[1].bottomPt, 2500);
      expect(slices[2].topPt, 2500);
      expect(slices[2].bottomPt, 3760);
      expect(slices[3].topPt, 3760);
      expect(slices[3].bottomPt, 5000);
    });

    test('末尾剩余略大于最大片高时居中对半拆，避免切出极薄末片', () {
      // 720x2300（刚超 3.0）：targetH=1152, maxH=1728, minH=612
      const gutters = <TallPageGutterBand>[
        TallPageGutterBand(startPt: 1100, endPt: 1180),
      ];
      final slices = computeTallPdfPageSlices(
        physicalPageNumber: 1,
        widthPt: 720,
        heightPt: 2300,
        gutters: gutters,
      );
      expect(slices, hasLength(2));
      expect(slices[0].bottomPt, 1140);
      expect(slices[1].topPt, 1140);
      expect(slices[1].bottomPt, 2300);
      for (final s in slices) {
        expect(s.sliceHeightPt, greaterThanOrEqualTo(612));
      }
    });
  });

  group('parsePdfSliceEntryName & remapPhysicalPageToVirtual', () {
    test('非法格式返回 null，合法分片精确往返', () {
      expect(parsePdfSliceEntryName('page_0001.png'), isNull);
      expect(parsePdfSliceEntryName('page_0001.png#slice=bad'), isNull);
      expect(
        parsePdfSliceEntryName('page_0001.png#slice=500,500,1000'),
        isNull,
      );
      expect(parsePdfSliceEntryName('page_0001.png#slice=0,1200,1000'), isNull);
      expect(isPdfSliceEntryName('page_0001.png'), isFalse);
      expect(isPdfSliceEntryName('page_0001.png#slice=0,1152,20549'), isTrue);
    });

    test('物理页码正确映射到虚拟页首片', () {
      final p1 = computeTallPdfPageSlices(
        physicalPageNumber: 1,
        widthPt: 720,
        heightPt: 3600,
      );
      final p2 = computeTallPdfPageSlices(
        physicalPageNumber: 2,
        widthPt: 720,
        heightPt: 3600,
      );
      final all = <PdfPageSlice>[...p1, ...p2];
      expect(remapPhysicalPageToVirtual(1, all), 1);
      expect(remapPhysicalPageToVirtual(2, all), p1.length + 1);
      expect(remapPhysicalPageToVirtual(99, all), all.length);
    });
  });

  group('isTallStripBookPages', () {
    test('含虚拟切分页或半数以上超长页识别为条漫', () {
      expect(
        isTallStripBookPages(
          const <({int? width, int? height, bool fromTallStrip})>[
            (width: 800, height: 1200, fromTallStrip: false),
            (width: 800, height: 1200, fromTallStrip: false),
          ],
        ),
        isFalse,
      );
      expect(
        isTallStripBookPages(
          const <({int? width, int? height, bool fromTallStrip})>[
            (width: 1440, height: 2300, fromTallStrip: true),
          ],
        ),
        isTrue,
      );
      expect(
        isTallStripBookPages(
          const <({int? width, int? height, bool fromTallStrip})>[
            (width: 720, height: 20549, fromTallStrip: false),
            (width: 720, height: 15311, fromTallStrip: false),
          ],
        ),
        isTrue,
      );
      expect(
        isTallStripBookPages(
          const <({int? width, int? height, bool fromTallStrip})>[
            (width: null, height: null, fromTallStrip: false),
          ],
        ),
        isFalse,
      );
    });
  });
}
