import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:yomu/src/data/reader_prefs.dart';
import 'package:yomu/src/features/reader/reader_measured_dimensions.dart';
import 'package:yomu_domain/yomu_domain.dart';
import 'package:yomu_reader/yomu_reader.dart';

import 'support/fake_reader.dart';
import 'support/reader_harness.dart';

Future<Uint8List> _encodeSolidPng(int width, int height, Color color) async {
  final recorder = ui.PictureRecorder();
  final canvas = Canvas(recorder);
  canvas.drawRect(
    Rect.fromLTWH(0, 0, width.toDouble(), height.toDouble()),
    Paint()..color = color,
  );
  final picture = recorder.endRecording();
  final image = await picture.toImage(width, height);
  final data = await image.toByteData(format: ui.ImageByteFormat.png);
  image.dispose();
  picture.dispose();
  return data!.buffer.asUint8List();
}

/// 模拟页表尺寸缺失（如本地归档 64 页之后、外部散图目录或服务端未返回尺寸）的仓库。
final class _UnknownDimensionsReaderRepository extends FakeReaderRepository {
  _UnknownDimensionsReaderRepository({required this.pageBytes})
    : super(pageCount: pageBytes.length);

  final List<Uint8List> pageBytes;
  final Map<int, Uint8List> _cached = <int, Uint8List>{};

  @override
  Future<List<PageInfo>> pages(String bookId) async => <PageInfo>[
    for (var i = 1; i <= pageBytes.length; i++)
      PageInfo(number: i, mediaType: 'image/png'),
  ];

  @override
  Future<Uint8List> pageImage(String bookId, int page) async =>
      _cached[page] = pageBytes[page - 1];

  @override
  Uint8List? cachedPageImage(String bookId, int page) => _cached[page];

  @override
  Future<Uint8List> pageThumbnail(String bookId, int page) =>
      pageImage(bookId, page);

  @override
  Uint8List? cachedPageThumbnail(String bookId, int page) => _cached[page];
}

void main() {
  group('ReaderMeasuredDimensions', () {
    test('只填补缺失宽高的页，保留元数据已声明的尺寸', () {
      final measured = ReaderMeasuredDimensions();
      expect(measured.record(0, 100, 200), isTrue);
      expect(measured.record(0, 100, 200), isFalse, reason: '相同值不重复触发变更');
      expect(measured.record(1, 1800, 1200), isTrue);
      expect(measured.record(-1, 800, 1200), isFalse);
      expect(measured.record(2, 0, 1200), isFalse);

      const raw = <PageInfo>[
        PageInfo(number: 1, width: 800, height: 1200),
        PageInfo(number: 2),
        PageInfo(number: 3),
      ];
      final merged = measured.applyTo(raw);
      expect(merged[0].width, 800, reason: '已知元数据尺寸不被覆盖');
      expect(merged[0].height, 1200);
      expect(merged[1].width, 1800);
      expect(merged[1].height, 1200);
      expect(merged[2].width, isNull);
    });

    test('无任何匹配项时原样返回原列表实例', () {
      final measured = ReaderMeasuredDimensions()..record(0, 800, 1200);
      const raw = <PageInfo>[PageInfo(number: 1, width: 800, height: 1200)];
      expect(identical(measured.applyTo(raw), raw), isTrue);
    });
  });

  group('运行时页尺寸回流驱动宽页切分', () {
    testWidgets('初始页表 width/height 为 null 时，预取/加载到真实宽图后自动切分并稳定翻页', (
      WidgetTester tester,
    ) async {
      final portrait = await tester.runAsync(
        () => _encodeSolidPng(40, 60, const Color(0xFF336699)),
      );
      final wide = await tester.runAsync(
        () => _encodeSolidPng(120, 60, const Color(0xFF993366)),
      );
      final repo = _UnknownDimensionsReaderRepository(
        pageBytes: <Uint8List>[portrait!, wide!, portrait],
      );

      await pumpReader(
        tester,
        repository: repo,
        book: Book(
          id: 'b1',
          seriesId: 's1',
          name: 'Vol. 1',
          number: '1',
          pagesCount: 3,
          readProgress: ReadProgress(
            page: 1,
            completed: false,
            lastModified: DateTime.utc(2026, 1, 1),
          ),
        ),
        direction: ReadingDirection.leftToRight,
        initialPrefs: const ReaderPrefs(
          global: ReaderConfig(
            mode: ReaderModeChoice.single,
            splitWidePages: WidePageSplitMode.always,
            pageTurn: ReaderPageTurnChoice.none,
          ),
        ),
      );
      await tester.pumpAndSettle();

      // 第 2 页虽然初始 width/height 为 null，但预取已加载其字节并回流 120×60 宽图尺寸，
      // 因此虚拟页总数已从 3 自动更新为 4，且第 1 页阅读位置不跳动。
      expect(find.text('1 / 4'), findsOneWidget);
      expect(find.byKey(const Key('reader-image-0')), findsOneWidget);

      // 翻到第 2 页 → 自动切成左半、再翻一次 → 右半。
      await tapRight(tester);
      expect(find.text('2 / 4'), findsOneWidget);
      expect(find.byKey(const Key('reader-image-1-left')), findsOneWidget);

      await tapRight(tester);
      expect(find.text('3 / 4'), findsOneWidget);
      expect(find.byKey(const Key('reader-image-1-right')), findsOneWidget);

      await tapRight(tester);
      expect(find.text('4 / 4'), findsOneWidget);
      expect(find.byKey(const Key('reader-image-2')), findsOneWidget);
    });
  });
}
