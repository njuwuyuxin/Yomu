import 'dart:typed_data';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:yomu/src/widgets/reader_page.dart';
import 'package:yomu/src/widgets/reader_page_metrics.dart';
import 'package:yomu/src/widgets/reader_paged_view.dart';
import 'package:yomu/src/widgets/reader_palette.dart';
import 'package:yomu_domain/yomu_domain.dart';
import 'package:yomu_reader/yomu_reader.dart';

import '../support/fake_reader.dart';
import '../support/test_source_overrides.dart';

/// 构造一个带真实 IHDR 宽高的最小合法 PNG 头（足以被 `sniffImageDimensions` 识别）。
Uint8List _fakePngHeader(int width, int height) {
  final bytes = Uint8List(24);
  bytes.setAll(0, const <int>[
    0x89,
    0x50,
    0x4E,
    0x47,
    0x0D,
    0x0A,
    0x1A,
    0x0A,
    0x00,
    0x00,
    0x00,
    0x0D,
    0x49,
    0x48,
    0x44,
    0x52,
  ]);
  final view = ByteData.sublistView(bytes);
  view.setUint32(16, width);
  view.setUint32(20, height);
  return bytes;
}

class _InMemoryBytesReader extends FakeReaderRepository {
  _InMemoryBytesReader(this._overrideBytes);

  final Map<int, Uint8List> _overrideBytes;

  @override
  Uint8List? cachedPageImage(String bookId, int page) => _overrideBytes[page];

  @override
  Future<Uint8List> pageImage(String bookId, int page) async =>
      _overrideBytes[page] ?? await super.pageImage(bookId, page);
}

void main() {
  group('resolvePageDimensions', () {
    test('优先使用合法的页面元数据尺寸', () {
      const info = PageInfo(
        number: 1,
        mediaType: 'image/jpeg',
        width: 780,
        height: 1018,
      );
      expect(resolvePageDimensions(info, measured: (width: 500, height: 500)), (
        width: 780,
        height: 1018,
      ));
    });

    test('元数据缺失或为 0 时回退嗅探尺寸，最终回退兜底常量', () {
      const missing = PageInfo(number: 1, mediaType: 'image/jpeg');
      const zero = PageInfo(
        number: 2,
        mediaType: 'image/jpeg',
        width: 0,
        height: 0,
      );
      expect(
        resolvePageDimensions(missing, measured: (width: 780, height: 1018)),
        (width: 780, height: 1018),
      );
      expect(resolvePageDimensions(zero, measured: (width: 600, height: 837)), (
        width: 600,
        height: 837,
      ));
      expect(resolvePageDimensions(missing), (
        width: kFallbackPageWidth,
        height: kFallbackPageHeight,
      ));
      expect(resolvePageDimensions(zero), (
        width: kFallbackPageWidth,
        height: kFallbackPageHeight,
      ));
    });

    test('开启有效 BorderCrop 时按裁剪后比例换算内容尺寸', () {
      const info = PageInfo(
        number: 1,
        mediaType: 'image/png',
        width: 800,
        height: 1200,
      );
      expect(
        resolvePageDimensions(
          info,
          crop: const BorderCrop(
            left: 0.1,
            top: 0.05,
            right: 0.1,
            bottom: 0.05,
          ),
        ),
        (width: 640, height: 1080),
      );
      expect(resolvePageDimensions(info, crop: BorderCrop.none), (
        width: 800,
        height: 1200,
      ));
    });
  });

  group('ReaderPagedView 平板/多分辨率撑满回归', () {
    Future<Rect> pumpAndMeasureSpread(
      WidgetTester tester, {
      required Size viewport,
      required List<PageInfo> pages,
      required List<int> spread,
      bool doublePage = false,
      FitMode fit = FitMode.contain,
      FakeReaderRepository? repository,
    }) async {
      final repo = repository ?? FakeReaderRepository(pageCount: pages.length);
      tester.view.physicalSize = viewport;
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(
        ProviderScope(
          overrides: testSourceOverrides(reader: repo),
          child: MaterialApp(
            home: ReaderPagedView(
              sourceKey: kTestKomgaSourceKey,
              bookId: 'b1',
              pages: pages,
              spread: spread,
              rightToLeft: false,
              palette: ReaderPalette.dark,
              fit: fit,
              doublePage: doublePage,
              onTurn: (_) {},
              onToggleChrome: () {},
            ),
          ),
        ),
      );
      await tester.pump();
      // Positioned 包着整个跨页的 Row。
      final rowFinder = find.descendant(
        of: find.byType(ReaderPagedView),
        matching: find.byType(Row),
      );
      return tester.getRect(rowFinder);
    }

    const lowResPages = <PageInfo>[
      PageInfo(number: 1, mediaType: 'image/jpeg', width: 780, height: 1018),
      PageInfo(number: 2, mediaType: 'image/jpeg', width: 780, height: 1018),
      PageInfo(number: 3, mediaType: 'image/jpeg', width: 780, height: 1018),
    ];

    testWidgets('16:10 平板竖屏 (800×1280)：单页 780×1018 应 100% 撑满宽度', (
      WidgetTester tester,
    ) async {
      final rect = await pumpAndMeasureSpread(
        tester,
        viewport: const Size(800, 1280),
        pages: lowResPages,
        spread: const <int>[0],
      );
      expect(rect.width, closeTo(800, 0.5));
      expect(rect.height, closeTo(800 * (1018 / 780), 0.5));
    });

    testWidgets('4:3 平板竖屏 (768×1024)：单页 780×1018 应 100% 撑满宽度', (
      WidgetTester tester,
    ) async {
      final rect = await pumpAndMeasureSpread(
        tester,
        viewport: const Size(768, 1024),
        pages: lowResPages,
        spread: const <int>[0],
      );
      expect(rect.width, closeTo(768, 0.5));
      expect(rect.height, closeTo(768 * (1018 / 780), 0.5));
    });

    testWidgets('16:10 平板横屏 (1280×800)：封面单页与双页跨页均应 100% 撑满高度', (
      WidgetTester tester,
    ) async {
      final coverRect = await pumpAndMeasureSpread(
        tester,
        viewport: const Size(1280, 800),
        pages: lowResPages,
        spread: const <int>[0],
        doublePage: true,
      );
      expect(coverRect.height, closeTo(800, 0.5));
      expect(coverRect.width, closeTo(800 * (780 / 1018), 0.5));

      final spreadRect = await pumpAndMeasureSpread(
        tester,
        viewport: const Size(1280, 800),
        pages: lowResPages,
        spread: const <int>[1, 2],
        doublePage: true,
      );
      expect(spreadRect.height, closeTo(800, 0.5));
      expect(spreadRect.width, closeTo(800 * (1560 / 1018), 0.5));
    });

    testWidgets('4:3 平板横屏 (1024×768)：双页 780×1018×2 应 100% 撑满宽度', (
      WidgetTester tester,
    ) async {
      final rect = await pumpAndMeasureSpread(
        tester,
        viewport: const Size(1024, 768),
        pages: lowResPages,
        spread: const <int>[1, 2],
        doublePage: true,
      );
      expect(rect.width, closeTo(1024, 0.5));
      expect(rect.height, closeTo(1024 * (1018 / 1560), 0.5));
    });

    testWidgets('不同高度混排双页 (800×1200 + 800×1000) 取真实最大高度 1200 而非 1500', (
      WidgetTester tester,
    ) async {
      final rect = await pumpAndMeasureSpread(
        tester,
        viewport: const Size(1024, 768),
        pages: const <PageInfo>[
          PageInfo(
            number: 1,
            mediaType: 'image/jpeg',
            width: 800,
            height: 1200,
          ),
          PageInfo(
            number: 2,
            mediaType: 'image/jpeg',
            width: 800,
            height: 1000,
          ),
        ],
        spread: const <int>[0, 1],
        doublePage: true,
      );
      // 1600×1200 正好 4:3，应完整撑满 1024×768。
      expect(rect.width, closeTo(1024, 0.5));
      expect(rect.height, closeTo(768, 0.5));
    });

    testWidgets('元数据缺宽高（如 CBR/CB7 第 2 页）时从字节嗅探真实尺寸并撑满平板', (
      WidgetTester tester,
    ) async {
      final repo = _InMemoryBytesReader(<int, Uint8List>{
        1: _fakePngHeader(780, 1018),
      });
      final rect = await pumpAndMeasureSpread(
        tester,
        viewport: const Size(768, 1024),
        pages: const <PageInfo>[PageInfo(number: 1, mediaType: 'image/png')],
        spread: const <int>[0],
        repository: repo,
      );
      expect(rect.width, closeTo(768, 0.5));
      expect(rect.height, closeTo(768 * (1018 / 780), 0.5));
    });
  });
}
