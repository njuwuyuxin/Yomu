import 'dart:async';

import 'package:flutter/services.dart' show LogicalKeyboardKey;
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_test/flutter_test.dart';
import 'package:yomu_design_system/yomu_design_system.dart';
import 'package:yomu_domain/yomu_domain.dart';
import 'package:yomu/src/data/reader_prefs.dart';
import 'package:yomu/src/data/shelf_failure.dart';
import 'package:yomu/src/providers/settings_provider.dart';
import 'package:yomu/src/widgets/book_hero_tag.dart';
import 'package:yomu/src/widgets/page_curl.dart';
import 'package:yomu/src/widgets/reader_paged_view.dart';
import 'package:yomu_platform/yomu_platform.dart';
import 'package:material_ui/material_ui.dart';

import 'support/fake_library.dart';
import 'support/fake_reader.dart';
import 'support/fakes.dart';
import 'support/reader_harness.dart';

/// 阅读器的基础行为：打开/翻页/进度/失败态，以及三种模式的渲染。
/// 设置面板（模式持久化、亮度、常亮、跳页）在 `reader_settings_test.dart`。
void main() {
  testWidgets('打开即显示第一页与页码', (WidgetTester tester) async {
    final repository = FakeReaderRepository();
    await pumpReader(tester, repository: repository, book: demoReaderBook());

    expect(find.text('1 / 3'), findsOneWidget);
    // 只看页图本身：chrome 里的缩略图滑条也是 `Image`，按类型数会把它算进来。
    expect(find.byKey(const Key('reader-image-0')), findsOneWidget);
    expect(repository.pageImageCalls, greaterThanOrEqualTo(1));
  });

  testWidgets('继续阅读开场：封面 Hero 先在场，转场后让位给页图', (WidgetTester tester) async {
    final tag = bookHeroTag('b1');
    final repository = FakeReaderRepository();
    // 把首页图卡住：封面不能在页图还没到时先淡出（设备上会露出黑底转圈）。
    final gate = Completer<void>();
    repository.pageGates[1] = gate;
    await pumpReader(
      tester,
      repository: repository,
      library: FakeLibraryRepository(ondeck: demoOndeck()),
      book: demoReaderBook(),
      heroTag: tag,
      settle: false,
    );

    // 第一帧：Hero 落点已经在，且和继续阅读卡片用同一个 tag。
    expect(find.byKey(const Key('reader-opening-hero')), findsOneWidget);
    expect(
      find.byWidgetPredicate(
        (Widget widget) => widget is Hero && widget.tag == tag,
      ),
      findsOneWidget,
    );

    // 页图没来之前，封面必须还在。
    await tester.pump(const Duration(milliseconds: 600));
    expect(find.byKey(const Key('reader-opening-hero')), findsOneWidget);

    // 页图到了才淡出，页面图接管（不会一直盖着阅读区）。
    gate.complete();
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('reader-opening-hero')), findsNothing);
    expect(find.byKey(const Key('reader-image-0')), findsOneWidget);
  });

  testWidgets('横屏自动双页（auto 模式）', (WidgetTester tester) async {
    await pumpReader(
      tester,
      book: demoReaderBook(),
      viewSize: const Size(844 * 3, 390 * 3),
    );

    final view = tester.widget<ReaderPagedView>(find.byType(ReaderPagedView));
    expect(view.doublePage, isTrue);
  });

  testWidgets('横屏自动双页：关掉开关后横屏保持单页', (WidgetTester tester) async {
    await pumpReader(
      tester,
      book: demoReaderBook(),
      viewSize: const Size(844 * 3, 390 * 3),
      initialPrefs: const ReaderPrefs(landscapeAutoDoublePage: false),
    );

    final view = tester.widget<ReaderPagedView>(find.byType(ReaderPagedView));
    expect(view.doublePage, isFalse);
  });

  testWidgets('横屏自动双页：竖屏选的是单页，回竖屏还是单页（不粘在双页）', (WidgetTester tester) async {
    await pumpReader(
      tester,
      book: demoReaderBook(),
      initialPrefs: const ReaderPrefs(
        global: ReaderConfig(mode: ReaderModeChoice.single),
      ),
    );

    // 竖屏：显式单页。
    expect(
      tester.widget<ReaderPagedView>(find.byType(ReaderPagedView)).doublePage,
      isFalse,
    );

    // 转横屏：即使显式选了单页，也自动切双页。
    tester.view.physicalSize = const Size(844 * 3, 390 * 3);
    await tester.pumpAndSettle();
    expect(
      tester.widget<ReaderPagedView>(find.byType(ReaderPagedView)).doublePage,
      isTrue,
    );

    // 转回竖屏：回到他原来的单页，而不是留在双页。
    tester.view.physicalSize = const Size(390 * 3, 844 * 3);
    await tester.pumpAndSettle();
    expect(
      tester.widget<ReaderPagedView>(find.byType(ReaderPagedView)).doublePage,
      isFalse,
    );
  });

  testWidgets('横屏自动双页：竖屏本来就是双页，回竖屏继续双页', (WidgetTester tester) async {
    await pumpReader(
      tester,
      book: demoReaderBook(),
      initialPrefs: const ReaderPrefs(
        global: ReaderConfig(mode: ReaderModeChoice.double),
      ),
    );

    tester.view.physicalSize = const Size(844 * 3, 390 * 3);
    await tester.pumpAndSettle();
    expect(
      tester.widget<ReaderPagedView>(find.byType(ReaderPagedView)).doublePage,
      isTrue,
    );

    tester.view.physicalSize = const Size(390 * 3, 844 * 3);
    await tester.pumpAndSettle();
    expect(
      tester.widget<ReaderPagedView>(find.byType(ReaderPagedView)).doublePage,
      isTrue,
      reason: '竖屏本来就选了双页，回竖屏应该保持双页',
    );
  });

  testWidgets('转屏不丢页码：横屏第 4 页回到竖屏还是第 4 页', (WidgetTester tester) async {
    await pumpReader(
      tester,
      repository: FakeReaderRepository(pageCount: 6),
      book: demoReaderBook(),
    );

    // 竖屏单页翻到第 3 页。
    await tapRight(tester);
    await tapRight(tester);
    expect(find.text('3 / 6'), findsOneWidget);

    // 横屏：双页，第 3 页所在的那一屏是「两页」的标注（3–4 或 2–3，取决于封面分组）。
    tester.view.physicalSize = const Size(844 * 3, 390 * 3);
    await tester.pumpAndSettle();
    final landscapeView = tester.widget<ReaderPagedView>(
      find.byType(ReaderPagedView),
    );
    expect(landscapeView.doublePage, isTrue);
    expect(landscapeView.spread, contains(2));
    expect(landscapeView.spread, hasLength(2));
    expect(find.text('3 / 6'), findsNothing, reason: '横屏页码是跨页标注');

    // 回竖屏：还是第 3 页。
    tester.view.physicalSize = const Size(390 * 3, 844 * 3);
    await tester.pumpAndSettle();
    expect(find.text('3 / 6'), findsOneWidget);
  });

  testWidgets('长按缩略图从这一页重新分组，再长按恢复自动', (WidgetTester tester) async {
    await pumpReader(
      tester,
      repository: FakeReaderRepository(pageCount: 6),
      book: demoReaderBook(),
      initialPrefs: const ReaderPrefs(
        global: ReaderConfig(mode: ReaderModeChoice.double),
      ),
    );

    // 先跳到第 3 页：默认它在 [1,2] 这一屏里。
    await openPages(tester);
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('page-thumb-3')));
    await tester.pumpAndSettle();
    var view = tester.widget<ReaderPagedView>(find.byType(ReaderPagedView));
    expect(view.spread, <int>[1, 2]);

    // 从第 3 页开始重新配对：第 3 页变成新一屏的第一页。
    await openPages(tester);
    await tester.pumpAndSettle();
    await tester.longPress(find.byKey(const Key('page-thumb-3')));
    await tester.pumpAndSettle();
    view = tester.widget<ReaderPagedView>(find.byType(ReaderPagedView));
    expect(view.spread, <int>[2, 3]);

    // 再长按同一页：恢复自动分组。
    await openPages(tester);
    await tester.pumpAndSettle();
    await tester.longPress(find.byKey(const Key('page-thumb-3')));
    await tester.pumpAndSettle();
    view = tester.widget<ReaderPagedView>(find.byType(ReaderPagedView));
    expect(view.spread, <int>[1, 2]);
  });

  testWidgets('长按缩略图分享此页', (WidgetTester tester) async {
    final shared = <int>[];
    await pumpReader(
      tester,
      book: demoReaderBook(),
      onSharePage: (int page) async => shared.add(page),
    );

    await tester.longPress(find.byKey(const Key('reader-thumb-1')));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('reader-page-share')), findsOneWidget);
    await tester.tap(find.byKey(const Key('reader-page-share')));
    await tester.pumpAndSettle();

    expect(shared, <int>[1]);
  });

  testWidgets('键盘方向键 / PageDown / 空格翻页', (WidgetTester tester) async {
    await pumpReader(tester, book: demoReaderBook());

    await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
    await tester.pumpAndSettle();
    expect(find.text('2 / 3'), findsOneWidget);

    await tester.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
    await tester.pumpAndSettle();
    expect(find.text('1 / 3'), findsOneWidget);

    await tester.sendKeyEvent(LogicalKeyboardKey.pageDown);
    await tester.pumpAndSettle();
    expect(find.text('2 / 3'), findsOneWidget);

    await tester.sendKeyEvent(LogicalKeyboardKey.space);
    await tester.pumpAndSettle();
    expect(find.text('3 / 3'), findsOneWidget);
  });

  testWidgets('隐身模式：本次阅读不回写进度，关闭后恢复', (WidgetTester tester) async {
    final repository = FakeReaderRepository();
    await pumpReader(tester, repository: repository, book: demoReaderBook());
    repository.saved.clear();

    await tapReaderMenu(tester, 'reader-incognito-button');
    await tapRight(tester);
    await tester.pump(const Duration(milliseconds: 700));
    expect(repository.saved, isEmpty);

    await tapReaderMenu(tester, 'reader-incognito-button');
    await tapRight(tester);
    await tester.pump(const Duration(milliseconds: 700));
    expect(repository.saved.last.page, 3);
  });

  testWidgets('离线时顶栏出现缓存提示（阅读区不挤占）', (WidgetTester tester) async {
    await pumpReader(tester, book: demoReaderBook(), offline: true);

    expect(find.byIcon(Icons.cloud_off_outlined), findsOneWidget);
    expect(find.text('1 / 3'), findsOneWidget);
  });

  testWidgets('有进度时从上次那一页继续', (WidgetTester tester) async {
    final book = Book(
      id: 'b1',
      seriesId: 's1',
      name: 'Vol. 1',
      number: '1',
      pagesCount: 3,
      readProgress: ReadProgress(
        page: 2,
        completed: false,
        lastModified: DateTime.utc(2026, 1, 1),
      ),
    );
    await pumpReader(tester, book: book);

    expect(find.text('2 / 3'), findsOneWidget);
  });

  testWidgets('点右侧翻页，并在防抖后把进度写回服务端', (WidgetTester tester) async {
    final repository = FakeReaderRepository();
    await pumpReader(tester, repository: repository, book: demoReaderBook());

    await tapRight(tester);
    expect(find.text('2 / 3'), findsOneWidget);

    // 防抖 600ms 内不应写；等过去之后写一次第 2 页。
    expect(repository.saved, isEmpty);
    await tester.pump(const Duration(milliseconds: 700));
    expect(repository.saved, <({int page, bool completed})>[
      (page: 2, completed: false),
    ]);
  });

  testWidgets('翻到最后一页时 completed 置真', (WidgetTester tester) async {
    final repository = FakeReaderRepository();
    await pumpReader(tester, repository: repository, book: demoReaderBook());

    await tapRight(tester);
    await tapRight(tester);
    expect(find.text('3 / 3'), findsOneWidget);

    await tester.pump(const Duration(milliseconds: 700));
    expect(repository.saved.last, (page: 3, completed: true));
  });

  testWidgets('右到左的书：点左侧才是下一页', (WidgetTester tester) async {
    await pumpReader(
      tester,
      book: demoReaderBook(),
      direction: ReadingDirection.rightToLeft,
    );

    await tapLeft(tester);
    expect(find.text('2 / 3'), findsOneWidget);
  });

  testWidgets('点中间隐藏/显示顶栏与底栏', (WidgetTester tester) async {
    await pumpReader(tester, book: demoReaderBook());
    expect(find.byTooltip('Close'), findsOneWidget);

    // 中间区域要等双击判定窗口过去，单击才生效（见 UI-P1-6）。
    await tapMiddle(tester);
    expect(find.byTooltip('Close'), findsNothing);

    await tapMiddle(tester);
    expect(find.byTooltip('Close'), findsOneWidget);
  });

  testWidgets('页列表加载失败 → 错误页 + 重试', (WidgetTester tester) async {
    final repository = FakeReaderRepository(
      pagesFailure: const NetworkFailure(),
    );
    await pumpReader(tester, repository: repository, book: demoReaderBook());

    expect(find.text('Cannot reach the server'), findsOneWidget);

    repository.pagesFailure = null;
    await tester.tap(find.text('Retry'));
    await tester.pumpAndSettle();

    expect(find.text('1 / 3'), findsOneWidget);
  });

  testWidgets('单页图加载失败 → 页内提示 + 重试', (WidgetTester tester) async {
    final repository = FakeReaderRepository(
      imageFailure: const ServerFailure(),
    );
    await pumpReader(tester, repository: repository, book: demoReaderBook());

    expect(find.text('Server error'), findsOneWidget);
    expect(find.text('1 / 3'), findsOneWidget, reason: '页码仍应可用');

    repository.imageFailure = null;
    await tester.tap(find.text('Retry'));
    await tester.pumpAndSettle();

    expect(find.byKey(const Key('reader-image-0')), findsOneWidget);
  });

  testWidgets('进度回写失败不影响继续阅读', (WidgetTester tester) async {
    final repository = FakeReaderRepository(
      saveFailure: const NetworkFailure(),
    );
    await pumpReader(tester, repository: repository, book: demoReaderBook());

    await tapRight(tester);
    await tester.pump(const Duration(milliseconds: 700));

    expect(find.text('2 / 3'), findsOneWidget);
  });

  group('音量键翻页', () {
    testWidgets('音量下下一页、音量上上一页（单页）', (WidgetTester tester) async {
      final keys = FakeHardwareKeys();
      await pumpReader(tester, book: demoReaderBook(), hardwareKeys: keys);
      expect(find.text('1 / 3'), findsOneWidget);

      keys.emit(PageTurnKey.next);
      await tester.pumpAndSettle();
      expect(find.text('2 / 3'), findsOneWidget);

      keys.emit(PageTurnKey.previous);
      await tester.pumpAndSettle();
      expect(find.text('1 / 3'), findsOneWidget);

      await keys.close();
    });

    testWidgets('双页模式按屏翻页', (WidgetTester tester) async {
      final keys = FakeHardwareKeys();
      await pumpReader(tester, book: demoReaderBook(), hardwareKeys: keys);
      await pickMode(tester, ReaderModeChoice.double);
      expect(find.text('1 / 3'), findsOneWidget);

      keys.emit(PageTurnKey.next);
      await tester.pumpAndSettle();
      expect(find.text('2–3 / 3'), findsOneWidget);

      keys.emit(PageTurnKey.previous);
      await tester.pumpAndSettle();
      expect(find.text('1 / 3'), findsOneWidget);

      await keys.close();
    });

    testWidgets('纵向连续模式忽略音量键（滚动优先）', (WidgetTester tester) async {
      final keys = FakeHardwareKeys();
      await pumpReader(
        tester,
        book: demoReaderBook(),
        direction: ReadingDirection.vertical,
        hardwareKeys: keys,
      );
      expect(find.byKey(const Key('reader-vertical-list')), findsOneWidget);

      keys.emit(PageTurnKey.next);
      await tester.pumpAndSettle();

      expect(find.text('1 / 3'), findsOneWidget);
      await keys.close();
    });
  });

  group('双页跨页', () {
    testWidgets('封面单独一屏，后两页并成一屏', (WidgetTester tester) async {
      await pumpReader(tester, book: demoReaderBook());
      await pickMode(tester, ReaderModeChoice.double);

      // 第 1 屏只有封面。
      expect(find.text('1 / 3'), findsOneWidget);
      expect(find.byKey(const Key('reader-image-0')), findsOneWidget);
      expect(find.byKey(const Key('reader-image-1')), findsNothing);

      await tapRight(tester);
      expect(find.text('2–3 / 3'), findsOneWidget);
      expect(find.byKey(const Key('reader-image-1')), findsOneWidget);
      expect(find.byKey(const Key('reader-image-2')), findsOneWidget);
    });

    testWidgets('右到左时后一页画在左边', (WidgetTester tester) async {
      await pumpReader(
        tester,
        book: demoReaderBook(),
        direction: ReadingDirection.rightToLeft,
      );
      await pickMode(tester, ReaderModeChoice.double);
      // RTL：点左侧才是"下一页"。
      await tapLeft(tester);
      expect(find.text('2–3 / 3'), findsOneWidget);

      final page2 = tester.getTopLeft(find.byKey(const Key('reader-image-1')));
      final page3 = tester.getTopLeft(find.byKey(const Key('reader-image-2')));
      expect(page3.dx, lessThan(page2.dx), reason: '日漫后一页应在左');
    });

    testWidgets('宽页（跨页大图）单独占一屏，不和相邻页挤在一起', (WidgetTester tester) async {
      final repository = FakeReaderRepository(
        pageSizes: <({int width, int height})>[
          (width: 800, height: 1200),
          (width: 1600, height: 1000), // 宽页
          (width: 800, height: 1200),
        ],
      );
      await pumpReader(tester, repository: repository, book: demoReaderBook());
      await pickMode(tester, ReaderModeChoice.double);

      await tapRight(tester);
      expect(find.text('2 / 3'), findsOneWidget);
      expect(find.byKey(const Key('reader-image-1')), findsOneWidget);
      expect(find.byKey(const Key('reader-image-2')), findsNothing);
    });

    testWidgets('切模式不丢页码：单页第 2 页 ↔ 双页 2–3', (WidgetTester tester) async {
      await pumpReader(tester, book: demoReaderBook());
      await tapRight(tester);
      expect(find.text('2 / 3'), findsOneWidget);

      await pickMode(tester, ReaderModeChoice.double);
      expect(find.text('2–3 / 3'), findsOneWidget);

      await pickMode(tester, ReaderModeChoice.single);
      expect(find.text('2 / 3'), findsOneWidget);
    });

    testWidgets('最后一屏包含末页时也要标 completed', (WidgetTester tester) async {
      final repository = FakeReaderRepository();
      await pumpReader(tester, repository: repository, book: demoReaderBook());
      await pickMode(tester, ReaderModeChoice.double);
      await tapRight(tester);
      expect(find.text('2–3 / 3'), findsOneWidget);

      await tester.pump(const Duration(milliseconds: 700));
      // 页码停在 2（这一屏的起始页），但已到末尾，completed 必须为真；
      // 否则系列进度会永远差一页。
      expect(repository.saved.last, (page: 2, completed: true));
    });
  });

  group('纵向连续', () {
    testWidgets('条漫方向默认进纵向连续', (WidgetTester tester) async {
      await pumpReader(
        tester,
        book: demoReaderBook(),
        direction: ReadingDirection.webtoon,
      );

      expect(find.byKey(const Key('reader-vertical-list')), findsOneWidget);
      expect(find.text('1 / 3'), findsOneWidget);
    });

    testWidgets('滚动后页码跟随，并把进度写回服务端', (WidgetTester tester) async {
      final repository = FakeReaderRepository();
      await pumpReader(
        tester,
        repository: repository,
        book: demoReaderBook(),
        direction: ReadingDirection.vertical,
      );

      await tester.drag(
        find.byKey(const Key('reader-vertical-list')),
        const Offset(0, -300),
      );
      await tester.pumpAndSettle();

      expect(find.text('2 / 3'), findsOneWidget);
      await tester.pump(const Duration(milliseconds: 700));
      expect(repository.saved.last.page, 2);
    });

    testWidgets('纵向模式底栏按钮不可用（只靠滚动）', (WidgetTester tester) async {
      await pumpReader(
        tester,
        book: demoReaderBook(),
        direction: ReadingDirection.vertical,
      );

      final prev = tester.widget<IconButton>(
        find.widgetWithIcon(IconButton, Icons.chevron_left),
      );
      expect(prev.onPressed, isNull);
    });
  });

  group('底栏页码与翻页箭头', () {
    testWidgets('底栏显示"还剩多少页"，翻页后跟着变（RDR-01）', (WidgetTester tester) async {
      await pumpReader(tester, book: demoReaderBook());

      // 3 页的书停在第 1 页 → 还剩 2 页。
      expect(find.text('2 pages left'), findsOneWidget);
      expect(find.text('3 pages'), findsNothing, reason: '底栏不该显示总页数');

      await tapRight(tester);
      expect(find.text('1 page left'), findsOneWidget);
      expect(find.text('2 pages left'), findsNothing);

      await tapRight(tester);
      expect(find.text('Last page'), findsOneWidget);
    });

    testWidgets('双页模式跨页到书末：底栏显示"最后一页"', (WidgetTester tester) async {
      await pumpReader(tester, book: demoReaderBook());
      await pickMode(tester, ReaderModeChoice.double);

      await tapRight(tester);
      expect(find.text('Last page'), findsOneWidget);
    });

    testWidgets('页码滑杆：拖到右端跳到最后一页（RDR-01）', (WidgetTester tester) async {
      await pumpReader(tester, book: demoReaderBook());

      final slider = find.byKey(const Key('reader-page-slider'));
      expect(slider, findsOneWidget);
      final rect = tester.getRect(slider);
      // 拖到轨道最右端：LTR 下就是最后一页。
      await tester.dragFrom(rect.center, Offset(rect.width, 0));
      await tester.pumpAndSettle();

      expect(find.text('3 / 3'), findsOneWidget);
      expect(find.text('Last page'), findsOneWidget);
    });

    testWidgets('RTL 时滑杆方向也翻转（最小值在右侧）', (WidgetTester tester) async {
      await pumpReader(
        tester,
        book: demoReaderBook(),
        direction: ReadingDirection.rightToLeft,
      );

      final slider = find.byKey(const Key('reader-page-slider'));
      final direction = tester.widget<Directionality>(
        find.ancestor(of: slider, matching: find.byType(Directionality)).first,
      );
      expect(direction.textDirection, TextDirection.rtl);
    });

    testWidgets('LTR：左侧是上一页，右侧是下一页（与点击区一致）', (WidgetTester tester) async {
      await pumpReader(tester, book: demoReaderBook());

      final previous = tester.getCenter(
        find.byKey(const Key('reader-previous-button')),
      );
      final next = tester.getCenter(
        find.byKey(const Key('reader-next-button')),
      );
      expect(previous.dx, lessThan(next.dx));

      await tester.tap(find.byKey(const Key('reader-next-button')));
      await tester.pumpAndSettle();
      expect(find.text('2 / 3'), findsOneWidget);

      await tester.tap(find.byKey(const Key('reader-previous-button')));
      await tester.pumpAndSettle();
      expect(find.text('1 / 3'), findsOneWidget);
    });

    testWidgets('RTL：左侧按钮变成下一页（和左侧点击区同一个方向）', (WidgetTester tester) async {
      await pumpReader(
        tester,
        book: demoReaderBook(),
        direction: ReadingDirection.rightToLeft,
      );

      final previous = tester.getCenter(
        find.byKey(const Key('reader-previous-button')),
      );
      final next = tester.getCenter(
        find.byKey(const Key('reader-next-button')),
      );
      expect(next.dx, lessThan(previous.dx), reason: '日漫下一页在左');

      // 点左侧的"下一页"按钮 → 前进；再点右侧的"上一页"按钮 → 回来。
      await tester.tap(find.byKey(const Key('reader-next-button')));
      await tester.pumpAndSettle();
      expect(find.text('2 / 3'), findsOneWidget);

      await tester.tap(find.byKey(const Key('reader-previous-button')));
      await tester.pumpAndSettle();
      expect(find.text('1 / 3'), findsOneWidget);
    });
  });

  group('页图预加载', () {
    testWidgets('打开第一页就把后面几屏取好了（不是翻页时才现取）', (WidgetTester tester) async {
      final repository = FakeReaderRepository(pageCount: 30);
      await pumpReader(tester, repository: repository, book: demoReaderBook());

      // 屏幕上只有第 1 页，但后面 4 屏（2–5）已经在取；否则翻两下就要等网络，
      // 那段空档就是用户看到的"加载中"。
      expect(repository.pageRequests, containsAll(<int>[2, 3, 4, 5]));
      expect(
        repository.pageRequests,
        isNot(contains(20)),
        reason: '只预热前面几屏，不该把整本都拖下来',
      );
    });

    testWidgets('翻页后预取跟着走：新位置往前 4 屏、往后 2 屏', (WidgetTester tester) async {
      final repository = FakeReaderRepository(pageCount: 30);
      await pumpReader(tester, repository: repository, book: demoReaderBook());

      await tapRight(tester);
      expect(find.text('2 / 30'), findsOneWidget);
      // 第 2 页：往前 4 屏（3–6）、往后 2 屏（1）都该被重新排上。
      expect(repository.pageRequests, containsAll(<int>[1, 3, 4, 5, 6]));
    });

    testWidgets('双页模式按"屏"预取：下一屏的第二页也不能漏', (WidgetTester tester) async {
      final repository = FakeReaderRepository(pageCount: 6);
      await pumpReader(tester, repository: repository, book: demoReaderBook());
      await pickMode(tester, ReaderModeChoice.double);

      // 第 1 屏只有封面，翻到第 2 屏（2–3）。
      await tapRight(tester);
      expect(find.text('2–3 / 6'), findsOneWidget);
      // 下一屏是 4–5。只按 `page + 1` 算的话第 5 页永远轮不到预热，
      // 结果就是"翻一屏有一页是空的"（每两屏闪一次）。
      expect(repository.pageRequests, containsAll(<int>[4, 5]));
    });

    testWidgets('紧接着的几屏会被解码进 ImageCache（翻页首帧就有像素）', (
      WidgetTester tester,
    ) async {
      final repository = FakeReaderRepository();
      await pumpReader(tester, repository: repository, book: demoReaderBook());

      final next = await repository.warmPage(2);
      // 测试的假时钟推不动真实解码，必须放一段真实时间。
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 300)),
      );

      expect(next, isNotNull);
      expect(
        PaintingBinding.instance.imageCache.containsKey(MemoryImage(next!)),
        isTrue,
        reason: '只抓字节不预解码的话，翻过去第一帧是空白（黑屏）',
      );
    });
  });

  group('翻页首帧（不能先闪一帧 loading）', () {
    testWidgets('翻到已预取的下一页：第一帧就有图', (WidgetTester tester) async {
      await pumpReader(
        tester,
        repository: FakeReaderRepository(pageCount: 5),
        book: demoReaderBook(),
      );

      await tapRightOneFrame(tester);

      // `pumpAndSettle` 会把中间那一帧 loading 吞掉，所以这里只推进一帧：
      // 用户看到的就是这一帧（黑底 + 转圈 = "闪一下"）。
      expect(find.byKey(const Key('reader-page-loading-1')), findsNothing);
      expect(find.byKey(const Key('reader-image-1')), findsOneWidget);
    });

    testWidgets('翻回已经读过的页：第一帧就有图', (WidgetTester tester) async {
      await pumpReader(
        tester,
        repository: FakeReaderRepository(pageCount: 5),
        book: demoReaderBook(),
      );
      await tapRight(tester);

      await tapLeftOneFrame(tester);

      expect(find.byKey(const Key('reader-page-loading-0')), findsNothing);
      expect(find.byKey(const Key('reader-image-0')), findsOneWidget);
    });

    testWidgets('真没加载好时：露出转圈，而不是拿上一页顶替', (WidgetTester tester) async {
      // 只有 3 页：页图 fixture 只有 3 张，页数一多会循环复用（p5 就是 p2），
      // "第 2 页没缓存"这个前提就不成立了。
      final repository = FakeReaderRepository();
      // 第 2 页"网络"挂住：预取也取不到，翻过去必然是冷的。
      final gate = Completer<void>();
      repository.pageGates[2] = gate;

      await pumpReader(tester, repository: repository, book: demoReaderBook());
      // 点击会先播翻页动画（约 400ms），动画结束才真正换页。
      await tapRightOneFrame(tester);
      await tester.pump(const Duration(milliseconds: 500));

      // 页码已经变了，图没有 → 必须明确显示"在加载"，不能继续画第 1 页：
      // 否则用户看到的是"页码变了、图没变"，会以为是 bug（真被这么反馈过）。
      expect(find.byKey(const Key('reader-image-0')), findsNothing);
      expect(find.byKey(const Key('reader-image-1')), findsNothing);
      expect(find.byKey(const Key('reader-page-loading-1')), findsOneWidget);
      expect(find.text('2 / 3'), findsOneWidget, reason: '页码照常前进');

      gate.complete();
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('reader-image-1')), findsOneWidget);
      expect(find.byKey(const Key('reader-page-loading-1')), findsNothing);
    });
  });

  group('墨水屏', () {
    testWidgets('阅读区改白底黑字（黑底会触发整屏全刷）', (WidgetTester tester) async {
      await pumpReader(tester, book: demoReaderBook(), forceEink: true);

      final scaffold = tester.widget<Scaffold>(find.byType(Scaffold).first);
      expect(scaffold.backgroundColor, AppTheme.einkPaper);

      final title = tester.widget<Text>(find.text('Vol. 1'));
      expect(title.style?.color, AppTheme.einkInk);
    });

    testWidgets('自动探测到墨水屏（没开强制开关）同样白底', (WidgetTester tester) async {
      await pumpReader(
        tester,
        book: demoReaderBook(),
        // 与真机一致：探测结果来自平台通道，这里直接给"是墨水屏"。
        // 主题仍是深色（模拟"全局主题还没来得及换"），阅读区也必须自己变白。
        extraOverrides: <Override>[
          einkDetectedProvider.overrideWith((ref) async => true),
        ],
      );

      final scaffold = tester.widget<Scaffold>(find.byType(Scaffold).first);
      expect(scaffold.backgroundColor, AppTheme.einkPaper);
      // 自动探测时卷页必须退化成瞬切：墨水屏上播卷页会疯狂全刷。
      expect(
        tester
            .widget<ReaderPagedView>(find.byType(ReaderPagedView))
            .style
            .effect,
        PageTurnEffect.none,
      );
    });

    testWidgets('墨水屏纵向模式同样是白底', (WidgetTester tester) async {
      await pumpReader(
        tester,
        book: demoReaderBook(),
        direction: ReadingDirection.webtoon,
        forceEink: true,
      );

      final scaffold = tester.widget<Scaffold>(find.byType(Scaffold).first);
      expect(scaffold.backgroundColor, AppTheme.einkPaper);
      expect(find.byKey(const Key('reader-vertical-list')), findsOneWidget);
    });
  });
}
