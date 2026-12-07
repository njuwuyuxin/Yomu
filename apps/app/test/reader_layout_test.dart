import 'package:flutter_test/flutter_test.dart';
import 'package:yomu_domain/yomu_domain.dart';
import 'package:yomu/src/features/reader/reader_layout.dart';
import 'package:yomu/src/features/reader/reader_progress_writer.dart';
import 'package:yomu_reader/yomu_reader.dart';

/// 竖版页（宽 < 高），双页模式会两两配对。
List<PageInfo> portrait(int count) => <PageInfo>[
  for (var i = 1; i <= count; i++)
    PageInfo(number: i, width: 1000, height: 1500),
];

/// 把宽幅合扫页插到指定位置（1 基页码）。
List<PageInfo> withWidePages(int count, Set<int> widePageNumbers) => <PageInfo>[
  for (var i = 1; i <= count; i++)
    PageInfo(
      number: i,
      width: widePageNumbers.contains(i) ? 2000 : 1000,
      height: 1500,
    ),
];

void main() {
  group('ReaderLayout', () {
    test('单页：首末页翻页边界', () {
      final first = ReaderLayout(
        pages: portrait(3),
        mode: ReadingMode.paged,
        page: 1,
      );
      expect(first.canGoBack, isFalse);
      expect(first.canGoForward, isTrue);
      expect(first.turnVirtualTarget(-1), isNull);
      expect(first.turnVirtualTarget(1), 1);
      expect(first.neighbour(-1), isNull);
      expect(first.neighbour(1), <int>[1]);
      expect(first.spread, <int>[0]);

      final last = ReaderLayout(
        pages: portrait(3),
        mode: ReadingMode.paged,
        page: 3,
      );
      expect(last.canGoForward, isFalse);
      expect(last.turnVirtualTarget(1), isNull);
      expect(last.completed, isTrue);
    });

    test('双页：封面单独、其余两两；最后一屏含末页即算读完', () {
      // 5 页：[0] [1,2] [3,4]
      final layout = ReaderLayout(
        pages: portrait(5),
        mode: ReadingMode.doublePage,
        page: 4,
      );
      expect(layout.spreads, <List<int>>[
        <int>[0],
        <int>[1, 2],
        <int>[3, 4],
      ]);
      expect(layout.spread, <int>[3, 4]);
      // page 4 ≠ total 5，但这一屏已含末页。
      expect(layout.completed, isTrue);
      expect(layout.canGoForward, isFalse);
      expect(layout.isCompletedAt(1), isFalse);
      // 第 4 页与第 5 页同一屏，翻到这一屏即两页都算读完。
      expect(layout.isCompletedAt(4), isTrue);
      expect(layout.isCompletedAt(5), isTrue);
      expect(layout.neighbour(-1), <int>[1, 2]);
    });

    test('纵向：不走翻页', () {
      final layout = ReaderLayout(
        pages: portrait(3),
        mode: ReadingMode.verticalScroll,
        page: 2,
      );
      expect(layout.spreads, isEmpty);
      expect(layout.canGoBack, isFalse);
      expect(layout.canGoForward, isFalse);
      expect(layout.turnVirtualTarget(1), isNull);
    });

    test('只有一页：单页与双页都直接读完、两边都翻不动', () {
      for (final mode in <ReadingMode>[
        ReadingMode.paged,
        ReadingMode.doublePage,
      ]) {
        final layout = ReaderLayout(pages: portrait(1), mode: mode, page: 1);
        expect(layout.completed, isTrue, reason: mode.name);
        expect(layout.canGoBack, isFalse, reason: mode.name);
        expect(layout.canGoForward, isFalse, reason: mode.name);
      }
    });
  });

  group('ReaderLayout 宽幅合扫页虚拟切分', () {
    test('关闭时虚拟页等于物理页，页码口径不变', () {
      final layout = ReaderLayout(
        pages: withWidePages(3, <int>{2}),
        mode: ReadingMode.paged,
        page: 1,
      );
      expect(layout.virtualTotal, 3);
      expect(layout.total, 3);
      expect(layout.isWideSplitActive, isFalse);
      expect(layout.canToggleTempMerge, isFalse);
    });

    test('开启后宽页拆成两页：虚拟页多一，翻一次只前进半页', () {
      final layout = ReaderLayout(
        pages: withWidePages(3, <int>{2}),
        mode: ReadingMode.paged,
        page: 2,
        splitWidePages: true,
      );
      expect(layout.total, 3);
      expect(layout.virtualTotal, 4);
      expect(layout.isWideSplitActive, isTrue);
      // 未指定半幅 → 落在该物理页首个虚拟页（LTR 先左）。
      expect(layout.virtualPage, 2);
      expect(layout.map.physicalIndexOf(layout.virtualIndex), 1);
      expect(layout.currentFrameHalf, PageHalf.left);
      expect(layout.canToggleTempMerge, isTrue);

      // 再翻一次仍是同一页的另一半。
      final next = layout.turnVirtualTarget(1);
      expect(next, 2);
      expect(layout.sequence.physicalPageAt(next!), 2);
      expect(layout.sequence.halfAt(next), PageHalf.right);

      // 再下一拍才离开到第 3 页。
      final third = layout.turnVirtualTarget(2);
      expect(layout.sequence.physicalPageAt(third!), 3);
      expect(layout.sequence.halfAt(third), PageHalf.full);
      expect(layout.page, 2);
    });

    test('RTL 先右后左', () {
      final layout = ReaderLayout(
        pages: withWidePages(3, <int>{2}),
        mode: ReadingMode.paged,
        page: 2,
        splitWidePages: true,
        rightToLeft: true,
      );
      expect(layout.currentFrameHalf, PageHalf.right);
      final next = layout.turnVirtualTarget(1)!;
      expect(layout.sequence.halfAt(next), PageHalf.left);
    });

    test('临时合页让该页回到单条记录，翻离自动恢复', () {
      final merged = ReaderLayout(
        pages: withWidePages(3, <int>{2}),
        mode: ReadingMode.paged,
        page: 2,
        splitWidePages: true,
        mergedWidePageIndex: 1,
      );
      expect(merged.virtualTotal, 3);
      expect(merged.currentFrameHalf, PageHalf.full);
      expect(merged.isTempMerged, isTrue);
      expect(merged.canToggleTempMerge, isTrue);

      final restored = ReaderLayout(
        pages: withWidePages(3, <int>{2}),
        mode: ReadingMode.paged,
        page: 2,
        splitWidePages: true,
      );
      expect(restored.virtualTotal, 4);
      expect(restored.isTempMerged, isFalse);
    });

    test('双页模式：两张合扫宽图各自拆半后两两配对，不会四页挤一屏', () {
      // 物理 4 页：2、3 都是合扫宽图 → 虚拟 6 页：0 | 1,2 | 3,4 | 5
      final layout = ReaderLayout(
        pages: withWidePages(4, <int>{2, 3}),
        mode: ReadingMode.doublePage,
        page: 3,
        splitWidePages: true,
      );
      expect(layout.virtualTotal, 6);
      expect(layout.spreads, <List<int>>[
        <int>[0],
        <int>[1, 2],
        <int>[3, 4],
        <int>[5],
      ]);
      for (final spread in layout.spreads) {
        expect(spread.length, lessThanOrEqualTo(2));
      }
      // 第 3 页（物理）首个虚拟页是屏 [1,2]... 之一。
      expect(layout.spread, <int>[3, 4]);
    });

    test('页码文案在拆分时标注虚拟总数', () {
      final layout = ReaderLayout(
        pages: withWidePages(3, <int>{2}),
        mode: ReadingMode.paged,
        page: 2,
        splitWidePages: true,
      );
      expect(layout.virtualPage, 2);
      expect(layout.virtualTotal, 4);
      expect(layout.page, 2);
      expect(layout.total, 3);
    });
  });

  group('ReaderProgressWriter', () {
    testWidgets('连续翻页只写最后停下的那一页', (WidgetTester tester) async {
      final written = <int>[];
      final writer = ReaderProgressWriter(
        write: (int page) async => written.add(page),
      );
      writer
        ..schedule(2)
        ..schedule(3)
        ..schedule(4);
      await tester.pump(ReaderProgressWriter.defaultDelay);
      expect(written, <int>[4]);
    });

    testWidgets('flush 立刻写、取消待写；同一页不重复写', (WidgetTester tester) async {
      final written = <int>[];
      final writer = ReaderProgressWriter(
        write: (int page) async => written.add(page),
      );
      writer.schedule(5);
      await writer.flush(5);
      await tester.pump(ReaderProgressWriter.defaultDelay);
      await writer.flush(5);
      expect(written, <int>[5]);
    });

    testWidgets('写失败不抛出，下次同一页会重试', (WidgetTester tester) async {
      var attempts = 0;
      final writer = ReaderProgressWriter(
        write: (int page) async {
          attempts++;
          if (attempts == 1) throw Exception('disk full');
        },
      );
      await writer.flush(7);
      await writer.flush(7);
      expect(attempts, 2);
    });

    testWidgets('dispose 后待写的不再执行', (WidgetTester tester) async {
      final written = <int>[];
      final writer = ReaderProgressWriter(
        write: (int page) async => written.add(page),
      );
      writer
        ..schedule(9)
        ..dispose();
      await tester.pump(ReaderProgressWriter.defaultDelay * 2);
      expect(written, isEmpty);
    });
  });
}
