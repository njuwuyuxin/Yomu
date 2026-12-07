import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:yomu/src/data/reader_prefs.dart';
import 'package:yomu/src/widgets/reader_page.dart';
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

  testWidgets('滑杆按虚拟页拖动，跳到的是对应的半页', (WidgetTester tester) async {
    await pumpWideSplitReader(tester);
    await tester.pumpAndSettle();

    final slider = tester.widget<Slider>(
      find.byKey(const Key('reader-page-slider')),
    );
    expect(slider.max, 4, reason: '滑杆刻度是虚拟页数');
    expect(slider.value, 1);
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
}
