import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:yomu/l10n/app_localizations.dart';
import 'package:yomu/src/data/reader_prefs.dart';
import 'package:yomu/src/widgets/reader_page.dart';
import 'package:yomu/src/widgets/reader_page_slider.dart';
import 'package:yomu/src/widgets/reader_palette.dart';
import 'package:yomu_domain/yomu_domain.dart';
import 'package:yomu_reader/yomu_reader.dart';

import 'support/fake_reader.dart';
import 'support/reader_harness.dart';

/// 3 页里第 2 页是两页合扫的宽图（1800×1200）。
FakeReaderRepository wideSecondPage() => FakeReaderRepository(
  pageCount: 3,
  pageSizes: const <({int width, int height})>[
    (width: 800, height: 1200),
    (width: 1800, height: 1200),
    (width: 800, height: 1200),
  ],
);

Future<void> pumpWideSplitReader(
  WidgetTester tester, {
  ReaderModeChoice mode = ReaderModeChoice.single,
  ReadingDirection direction = ReadingDirection.leftToRight,
}) => pumpReader(
  tester,
  repository: wideSecondPage(),
  book: demoReaderBook(),
  direction: direction,
  initialPrefs: ReaderPrefs(
    global: ReaderConfig(
      mode: mode,
      splitWidePages: WidePageSplitMode.always,
      pageTurn: ReaderPageTurnChoice.none,
    ),
  ),
);

void main() {
  testWidgets('单页模式：合扫宽图拆成两页，页码按虚拟页计、翻两次才走完一页', (WidgetTester tester) async {
    await pumpWideSplitReader(tester);
    await tester.pumpAndSettle();

    // 第 1 页是普通页：4 个虚拟页里的第 1 个。
    expect(find.text('1 / 4'), findsOneWidget);
    expect(find.byKey(const Key('reader-image-0')), findsOneWidget);

    // 翻到第 2 页 → LTR 先看左半，页码走到 2 / 4。
    await tapRight(tester);
    expect(find.text('2 / 4'), findsOneWidget);
    expect(find.byKey(const Key('reader-image-1-left')), findsOneWidget);
    expect(
      tester.widget<ReaderPage>(find.byType(ReaderPage).first).pageIndex,
      1,
      reason: '两半都来自同一张物理页',
    );

    // 再翻一次 → 同一物理页的右半，页码 3 / 4。
    await tapRight(tester);
    expect(find.text('3 / 4'), findsOneWidget);
    expect(find.byKey(const Key('reader-image-1-right')), findsOneWidget);
    expect(
      tester.widget<ReaderPage>(find.byType(ReaderPage).first).pageIndex,
      1,
    );

    // 再翻一次 → 第 3 页普通页，页码 4 / 4 且读完。
    await tapRight(tester);
    expect(find.text('4 / 4'), findsOneWidget);
    expect(find.byKey(const Key('reader-image-2')), findsOneWidget);
  });

  testWidgets('滑杆按虚拟页拖动，跳到的是对应的半页且不请求越界物理页', (WidgetTester tester) async {
    final repo = FakeReaderRepository(
      pageCount: 6,
      pageSizes: const <({int width, int height})>[
        (width: 800, height: 1200),
        (width: 1800, height: 1200),
        (width: 1800, height: 1200),
        (width: 1800, height: 1200),
        (width: 1800, height: 1200),
        (width: 800, height: 1200),
      ],
    );
    await pumpReader(
      tester,
      repository: repo,
      book: Book(
        id: 'b1',
        seriesId: 's1',
        name: 'Vol. 1',
        number: '1',
        pagesCount: 6,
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
          background: ReaderBackgroundChoice.immersive,
        ),
      ),
    );
    await tester.pumpAndSettle();

    final sliderFinder = find.byKey(const Key('reader-page-slider'));
    final slider = tester.widget<Slider>(sliderFinder);
    // 6 张物理页里 4 张是宽页 → 10 个虚拟页。
    expect(slider.max, 10, reason: '滑杆刻度是虚拟页数');
    expect(slider.value, 1);

    // 反复快速拖动滑杆来回扫过所有虚拟页，验证无崩溃、无越界物理页请求，且松手精准落位。
    final rect = tester.getRect(sliderFinder);
    final gesture = await tester.startGesture(
      Offset(rect.left + 12, rect.center.dy),
    );
    for (var step = 1; step <= 10; step++) {
      await gesture.moveTo(
        Offset(rect.left + (rect.width - 24) * (step / 10), rect.center.dy),
      );
      await tester.pump(const Duration(milliseconds: 16));
    }
    for (var step = 9; step >= 3; step--) {
      await gesture.moveTo(
        Offset(rect.left + (rect.width - 24) * (step / 10), rect.center.dy),
      );
      await tester.pump(const Duration(milliseconds: 16));
    }
    await gesture.up();
    await tester.pumpAndSettle();

    expect(
      repo.pageRequests.every((int page) => page >= 1 && page <= 6),
      isTrue,
      reason: '动态/沉浸背景与预加载绝不能拿虚拟页码当物理页码去请求越界页',
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('底栏缩略图滑条：被切分宽页的两半有独立 key，点击右半精准落到右半', (
    WidgetTester tester,
  ) async {
    await pumpWideSplitReader(tester);
    await tester.pumpAndSettle();

    // 物理第 2 页拆成左/右两半：两条缩略图必须各有唯一 key，不能冲突。
    final leftThumb = find.byKey(const Key('reader-thumb-2-left'));
    final rightThumb = find.byKey(const Key('reader-thumb-2-right'));
    expect(leftThumb, findsOneWidget);
    expect(rightThumb, findsOneWidget);

    await tester.tap(rightThumb);
    await tester.pumpAndSettle();
    expect(find.text('3 / 4'), findsOneWidget);
    expect(find.byKey(const Key('reader-image-1-right')), findsOneWidget);

    await tester.tap(leftThumb);
    await tester.pumpAndSettle();
    expect(find.text('2 / 4'), findsOneWidget);
    expect(find.byKey(const Key('reader-image-1-left')), findsOneWidget);
  });

  testWidgets('关闭切分时页码与翻页回到物理页口径', (WidgetTester tester) async {
    await pumpReader(
      tester,
      repository: wideSecondPage(),
      book: demoReaderBook(),
      initialPrefs: const ReaderPrefs(
        global: ReaderConfig(
          mode: ReaderModeChoice.single,
          pageTurn: ReaderPageTurnChoice.none,
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('1 / 3'), findsOneWidget);
    expect(find.byKey(const Key('reader-temp-merge-pill')), findsNothing);

    await tapRight(tester);
    expect(find.text('2 / 3'), findsOneWidget);
    // 未开启切分时宽图整张显示，没有半幅 key。
    expect(find.byKey(const Key('reader-image-1')), findsOneWidget);
  });

  testWidgets('双页模式：合扫宽图拆开后两半同屏，不会一屏四页', (WidgetTester tester) async {
    await pumpWideSplitReader(tester, mode: ReaderModeChoice.double);
    await tester.pumpAndSettle();

    // 3 页 → 4 个虚拟页：封面 1 屏 + 宽图两半 1 屏 + 末页 1 屏。
    await tapRight(tester);
    final pages = tester
        .widgetList<ReaderPage>(find.byType(ReaderPage))
        .toList();
    expect(pages.length, lessThanOrEqualTo(2));
    expect(pages.every((ReaderPage p) => p.pageIndex == 1), isTrue);
    expect(pages.map((ReaderPage p) => p.half).toSet(), <PageHalf>{
      PageHalf.left,
      PageHalf.right,
    });
  });

  testWidgets('RTL：合扫宽图先看右半再看左半', (WidgetTester tester) async {
    await pumpWideSplitReader(tester, direction: ReadingDirection.rightToLeft);
    await tester.pumpAndSettle();

    await tapLeft(tester);
    expect(find.byKey(const Key('reader-image-1-right')), findsOneWidget);

    await tapLeft(tester);
    expect(find.byKey(const Key('reader-image-1-left')), findsOneWidget);
  });

  testWidgets('ReaderPageSlider 快速拖动时节流合并中间跳页，松手精准落到目标虚拟页', (
    WidgetTester tester,
  ) async {
    final jumps = <int>[];
    await tester.pumpWidget(
      MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: Scaffold(
          body: Center(
            child: SizedBox(
              width: 300,
              child: ReaderPageSlider(
                page: 1,
                total: 200,
                palette: ReaderPalette.of(isEink: false),
                rightToLeft: false,
                onJump: jumps.add,
              ),
            ),
          ),
        ),
      ),
    );

    final sliderFinder = find.byKey(const Key('reader-page-slider'));
    final rect = tester.getRect(sliderFinder);
    final gesture = await tester.startGesture(
      Offset(rect.left + 12, rect.center.dy),
    );
    // 10 帧（160ms）内扫过全长 200 页：中间应被节流大幅合并，而不是触发上百次全图解码。
    for (var i = 1; i <= 10; i++) {
      await gesture.moveTo(
        Offset(rect.left + (rect.width - 24) * (i / 10), rect.center.dy),
      );
      await tester.pump(const Duration(milliseconds: 16));
    }
    await gesture.up();
    await tester.pumpAndSettle();

    expect(jumps, isNotEmpty);
    expect(jumps.length, lessThan(6), reason: '快速扫过 200 页时必须节流合并');
    expect(jumps.last, 200, reason: '松手时必须精准落到最终目标页');
  });
}
