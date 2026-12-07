import 'package:flutter/services.dart'
    show KeyDownEvent, KeyUpEvent, LogicalKeyboardKey, PhysicalKeyboardKey;
import 'package:flutter_test/flutter_test.dart';
import 'package:yomu/src/data/reader_prefs.dart';
import 'package:yomu/src/features/reader/reader_navigation_state.dart';
import 'package:yomu_domain/yomu_domain.dart';
import 'package:yomu_reader/yomu_reader.dart';

void main() {
  group('P3-1 ReaderNavigationState & resolveReaderKeyAction', () {
    final pages = <PageInfo>[
      const PageInfo(
        number: 1,
        mediaType: 'image/png',
        width: 800,
        height: 1200,
      ),
      const PageInfo(
        number: 2,
        mediaType: 'image/png',
        width: 2000,
        height: 1000,
      ),
      const PageInfo(
        number: 3,
        mediaType: 'image/png',
        width: 800,
        height: 1200,
      ),
    ];

    test('页码恢复、钳制与 0 页边界', () {
      final nav = ReaderNavigationState();
      expect(nav.resolvePage(total: 0, resumedPage: 5), 1);
      expect(nav.resolvePage(total: 3, resumedPage: null), 1);
      expect(nav.resolvePage(total: 3, resumedPage: 99), 3);
      expect(nav.resolvePage(total: 3, resumedPage: 2), 2);

      final jumped = nav.jumpTo(99, 3);
      expect(jumped, 3);
      expect(nav.page, 3);
      expect(nav.jumpPage, 3);
      expect(nav.jumpToken, 1);
    });

    test('宽页自动切分：翻页推进半个虚拟页，临时合页开关与翻离自动清空', () {
      final nav = ReaderNavigationState()
        ..direction = ReadingDirection.rightToLeft
        ..setPage(2);
      const config = ReaderConfig(
        mode: ReaderModeChoice.single,
        splitWidePages: WidePageSplitMode.autoPortrait,
      );

      final splitLayout = nav.buildLayout(
        pages: pages,
        tabletLayout: TabletLayoutChoice.auto,
        config: config,
        resumedPage: 1,
        groupFrom: null,
      );
      expect(splitLayout.isWideSplitActive, isTrue);
      // RTL 先读右半。
      expect(splitLayout.currentFrameHalf, PageHalf.right);

      // 在宽页第一半幅向前翻页应先切到另一半幅，物理页码保持 2。
      final halfTurn = nav.handlePagedTurn(
        layout: splitLayout,
        delta: 1,
        hasNextBook: true,
      );
      expect(halfTurn, isA<ReaderTurnMoved>());
      expect((halfTurn as ReaderTurnMoved).page, 2);
      expect(halfTurn.half, PageHalf.left);
      expect(nav.pageHalf, PageHalf.left);

      // 再翻一次才离开到第 3 页，半幅清空。
      final nextLayout = nav.buildLayout(
        pages: pages,
        tabletLayout: TabletLayoutChoice.auto,
        config: config,
        resumedPage: 1,
        groupFrom: null,
      );
      final nextTurn = nav.handlePagedTurn(
        layout: nextLayout,
        delta: 1,
        hasNextBook: true,
      );
      expect(nextTurn, isA<ReaderTurnMoved>());
      expect((nextTurn as ReaderTurnMoved).page, 3);
      expect(nav.pageHalf, isNull);

      // 临时合页开关切换；翻离该物理页时自动清空。
      nav.setPage(2, half: PageHalf.left);
      nav.toggleTempMerge(1);
      expect(nav.mergedWidePageIndex, 1);
      expect(nav.pageHalf, isNull);
      nav.setPage(3);
      expect(nav.mergedWidePageIndex, isNull);
    });

    test('滑杆跳转按虚拟页定位，落盘仍是物理页', () {
      final nav = ReaderNavigationState();
      const config = ReaderConfig(
        mode: ReaderModeChoice.single,
        splitWidePages: WidePageSplitMode.always,
      );
      final layout = nav.buildLayout(
        pages: pages,
        tabletLayout: TabletLayoutChoice.auto,
        config: config,
        resumedPage: 1,
        groupFrom: null,
      );
      expect(layout.virtualTotal, 4);

      // 第 4 个虚拟页 = 第 3 页（最后一张竖页）。
      final jumped = nav.jumpToVirtual(3, layout);
      expect(jumped, 3);
      expect(nav.page, 3);
      expect(nav.pageHalf, isNull);
      expect(nav.jumpPage, 3);
      expect(nav.jumpToken, 1);

      // 第 3 个虚拟页 = 第 2 页的右半（页序 1、2 左、2 右、3）。
      final halfJumped = nav.jumpToVirtual(2, layout);
      expect(halfJumped, 2);
      expect(nav.page, 2);
      expect(nav.pageHalf, PageHalf.right);
    });

    test('设置切换后位置保持：关闭切分仍停在同一物理页', () {
      final nav = ReaderNavigationState()..setPage(2, half: PageHalf.right);
      const split = ReaderConfig(
        mode: ReaderModeChoice.single,
        splitWidePages: WidePageSplitMode.always,
      );
      const plain = ReaderConfig(mode: ReaderModeChoice.single);
      final splitLayout = nav.buildLayout(
        pages: pages,
        tabletLayout: TabletLayoutChoice.auto,
        config: split,
        resumedPage: 1,
        groupFrom: null,
      );
      // 第 2 页右半 = 第 3 个虚拟页（页序 1、2 左、2 右、3）。
      expect(splitLayout.virtualPage, 3);
      final plainLayout = nav.buildLayout(
        pages: pages,
        tabletLayout: TabletLayoutChoice.auto,
        config: plain,
        resumedPage: 1,
        groupFrom: null,
      );
      expect(plainLayout.page, 2);
      expect(plainLayout.virtualTotal, 3);
      expect(plainLayout.isWideSplitActive, isFalse);
    });

    test('始终切分（force）：无视竖图与未知尺寸强制切半，纵向滚动仍不切分且支持临时合页', () {
      const unknownAndPortrait = <PageInfo>[
        PageInfo(number: 1, mediaType: 'image/png', width: 800, height: 1200),
        PageInfo(number: 2, mediaType: 'image/png'),
      ];
      final nav = ReaderNavigationState()
        ..direction = ReadingDirection.rightToLeft
        ..setPage(1);

      const forceConfig = ReaderConfig(
        mode: ReaderModeChoice.single,
        splitWidePages: WidePageSplitMode.force,
      );
      final forced = nav.buildLayout(
        pages: unknownAndPortrait,
        tabletLayout: TabletLayoutChoice.auto,
        config: forceConfig,
        resumedPage: 1,
        groupFrom: null,
      );
      expect(forced.isWideSplitActive, isTrue);
      expect(forced.virtualTotal, 4);
      expect(forced.currentFrameHalf, PageHalf.right);
      expect(forced.canToggleTempMerge, isTrue);

      nav.toggleTempMerge(0);
      final merged = nav.buildLayout(
        pages: unknownAndPortrait,
        tabletLayout: TabletLayoutChoice.auto,
        config: forceConfig,
        resumedPage: 1,
        groupFrom: null,
      );
      expect(merged.virtualTotal, 3);
      expect(merged.currentFrameHalf, PageHalf.full);
      expect(merged.isTempMerged, isTrue);

      const verticalForce = ReaderConfig(
        mode: ReaderModeChoice.vertical,
        splitWidePages: WidePageSplitMode.force,
      );
      final verticalLayout = nav.buildLayout(
        pages: unknownAndPortrait,
        tabletLayout: TabletLayoutChoice.auto,
        config: verticalForce,
        resumedPage: 1,
        groupFrom: null,
      );
      expect(verticalLayout.isWideSplitActive, isFalse);
      expect(verticalLayout.virtualTotal, 2);
    });

    test('末页继续向后翻页在存在下一本时触发 ReaderTurnOpenNextBook', () {
      final nav = ReaderNavigationState()..setPage(3);
      const config = ReaderConfig(mode: ReaderModeChoice.single);
      final layout = nav.buildLayout(
        pages: pages,
        tabletLayout: TabletLayoutChoice.auto,
        config: config,
        resumedPage: 1,
        groupFrom: null,
      );

      expect(
        nav.handlePagedTurn(layout: layout, delta: 1, hasNextBook: true),
        isA<ReaderTurnOpenNextBook>(),
      );
      expect(
        nav.handlePagedTurn(layout: layout, delta: 1, hasNextBook: false),
        isA<ReaderTurnNone>(),
      );
    });

    test('resolveReaderKeyAction 按 LTR/RTL 映射方向键、翻页键与 Escape，忽略 KeyUp', () {
      KeyDownEvent down(LogicalKeyboardKey k) => KeyDownEvent(
        physicalKey: PhysicalKeyboardKey.arrowRight,
        logicalKey: k,
        timeStamp: Duration.zero,
      );

      final ltrRight = resolveReaderKeyAction(
        down(LogicalKeyboardKey.arrowRight),
        rightToLeft: false,
      );
      expect((ltrRight! as ReaderTurnAction).delta, 1);

      final rtlRight = resolveReaderKeyAction(
        down(LogicalKeyboardKey.arrowRight),
        rightToLeft: true,
      );
      expect((rtlRight! as ReaderTurnAction).delta, -1);

      final rtlLeft = resolveReaderKeyAction(
        down(LogicalKeyboardKey.arrowLeft),
        rightToLeft: true,
      );
      expect((rtlLeft! as ReaderTurnAction).delta, 1);

      expect(
        (resolveReaderKeyAction(
                  down(LogicalKeyboardKey.space),
                  rightToLeft: true,
                )!
                as ReaderTurnAction)
            .delta,
        1,
      );
      expect(
        (resolveReaderKeyAction(
                  down(LogicalKeyboardKey.pageUp),
                  rightToLeft: false,
                )!
                as ReaderTurnAction)
            .delta,
        -1,
      );
      expect(
        resolveReaderKeyAction(
          down(LogicalKeyboardKey.escape),
          rightToLeft: false,
        ),
        isA<ReaderExitAction>(),
      );
      expect(
        resolveReaderKeyAction(
          const KeyUpEvent(
            physicalKey: PhysicalKeyboardKey.arrowRight,
            logicalKey: LogicalKeyboardKey.arrowRight,
            timeStamp: Duration.zero,
          ),
          rightToLeft: false,
        ),
        isNull,
      );
    });
  });
}
