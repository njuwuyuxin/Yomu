import 'package:test/test.dart';
import 'package:yomu_reader/yomu_reader.dart';

PageAspect portrait() => const PageAspect(width: 1000, height: 1500);

PageAspect wide() => const PageAspect(width: 2000, height: 1500);

/// 与 `buildVirtualPageMap` 配套使用的尺寸表：可以按物理页枚举。
PageAspect Function(int) aspectsOf(List<PageAspect> list) =>
    (int index) => index >= 0 && index < list.length
    ? list[index]
    : const PageAspect.unknown();

void main() {
  group('WidePageSplitMode.isActive', () {
    test('关闭时任何形态都不激活', () {
      for (final mode in <ReadingMode>[
        ReadingMode.paged,
        ReadingMode.doublePage,
        ReadingMode.verticalScroll,
      ]) {
        for (final landscape in <bool>[true, false]) {
          expect(
            WidePageSplitMode.off.isActive(mode: mode, landscape: landscape),
            isFalse,
          );
        }
      }
    });

    test('autoPortrait 仅竖屏激活，且纵向滚动永不激活', () {
      expect(
        WidePageSplitMode.autoPortrait.isActive(
          mode: ReadingMode.paged,
          landscape: false,
        ),
        isTrue,
      );
      expect(
        WidePageSplitMode.autoPortrait.isActive(
          mode: ReadingMode.paged,
          landscape: true,
        ),
        isFalse,
      );
      expect(
        WidePageSplitMode.autoPortrait.isActive(
          mode: ReadingMode.verticalScroll,
          landscape: false,
        ),
        isFalse,
      );
    });

    test('always 在单页与双页都激活、纵向滚动仍不激活，且不强制切普通页', () {
      expect(
        WidePageSplitMode.always.isActive(
          mode: ReadingMode.paged,
          landscape: true,
        ),
        isTrue,
      );
      expect(
        WidePageSplitMode.always.isActive(
          mode: ReadingMode.doublePage,
          landscape: false,
        ),
        isTrue,
      );
      expect(
        WidePageSplitMode.always.isActive(
          mode: ReadingMode.verticalScroll,
          landscape: true,
        ),
        isFalse,
      );
      expect(WidePageSplitMode.always.forceAll, isFalse);
      expect(WidePageSplitMode.autoPortrait.forceAll, isFalse);
      expect(WidePageSplitMode.off.forceAll, isFalse);
    });

    test('force（始终切分）在横竖屏单/双页均激活、纵向滚动仍不激活，且 forceAll 为 true', () {
      expect(
        WidePageSplitMode.force.isActive(
          mode: ReadingMode.paged,
          landscape: true,
        ),
        isTrue,
      );
      expect(
        WidePageSplitMode.force.isActive(
          mode: ReadingMode.doublePage,
          landscape: false,
        ),
        isTrue,
      );
      expect(
        WidePageSplitMode.force.isActive(
          mode: ReadingMode.verticalScroll,
          landscape: false,
        ),
        isFalse,
      );
      expect(WidePageSplitMode.force.forceAll, isTrue);
    });
  });

  group('PageHalf 几何', () {
    test('裁切区间固定为左右各半', () {
      expect(PageHalf.full.horizontalFraction, (left: 0.0, right: 1.0));
      expect(PageHalf.left.horizontalFraction, (left: 0.0, right: 0.5));
      expect(PageHalf.right.horizontalFraction, (left: 0.5, right: 1.0));
      expect(PageHalf.full.isSplit, isFalse);
      expect(PageHalf.left.opposite, PageHalf.right);
      expect(PageHalf.right.opposite, PageHalf.left);
      expect(PageHalf.full.opposite, PageHalf.full);
    });

    test('左右半宽严格等于原宽（含奇数边界）', () {
      expect(PageHalf.full.effectiveWidth(1800), 1800);
      for (final width in <int>[2, 3, 4, 1800, 1801, 4097]) {
        final left = PageHalf.left.effectiveWidth(width);
        final right = PageHalf.right.effectiveWidth(width);
        expect(left + right, width, reason: 'width=$width');
        expect(left, greaterThanOrEqualTo(1));
        expect(right, greaterThanOrEqualTo(1));
      }
      expect(PageHalf.left.effectiveWidth(1801), 901);
      expect(PageHalf.right.effectiveWidth(1801), 900);
    });

    test('1px 退化页不再对半（否则半宽会变成 0）', () {
      for (final half in PageHalf.values) {
        expect(half.effectiveWidth(1), 1);
        expect(half.effectiveWidth(0), 0);
      }
    });
  });

  group('buildVirtualPageMap', () {
    test('0 页与负页返回空表', () {
      expect(
        buildVirtualPageMap(
          physicalCount: 0,
          aspectAt: aspectsOf(<PageAspect>[]),
        ).isEmpty,
        isTrue,
      );
      expect(
        buildVirtualPageMap(
          physicalCount: -3,
          aspectAt: aspectsOf(<PageAspect>[]),
        ).isEmpty,
        isTrue,
      );
    });

    test('未启用拆分时是恒等映射', () {
      final map = buildVirtualPageMap(
        physicalCount: 3,
        splitEnabled: false,
        aspectAt: aspectsOf(<PageAspect>[portrait(), wide(), portrait()]),
      );
      expect(map.length, 3);
      expect(map.hasSplits, isFalse);
      expect(map.widePhysicalIndexes, isEmpty);
      for (var i = 0; i < 3; i++) {
        expect(map[i].physicalIndex, i);
        expect(map[i].half, PageHalf.full);
      }
    });

    test('全竖页时不拆分，虚拟页数等于物理页数', () {
      final map = buildVirtualPageMap(
        physicalCount: 4,
        aspectAt: aspectsOf(<PageAspect>[
          portrait(),
          portrait(),
          portrait(),
          portrait(),
        ]),
      );
      expect(map.length, 4);
      expect(map.hasSplits, isFalse);
      expect(map.widePhysicalIndexes, isEmpty);
    });

    test('RTL 宽页展开为先右后左两条，LTR 反之', () {
      final rtl = buildVirtualPageMap(
        physicalCount: 1,
        rightToLeft: true,
        aspectAt: aspectsOf(<PageAspect>[wide()]),
      );
      expect(rtl.length, 2);
      expect(rtl[0].half, PageHalf.right);
      expect(rtl[1].half, PageHalf.left);
      expect(rtl[0].physicalIndex, 0);
      expect(rtl[1].physicalIndex, 0);
      expect(rtl.hasSplits, isTrue);
      expect(rtl.widePhysicalIndexes, <int>{0});

      final ltr = buildVirtualPageMap(
        physicalCount: 1,
        aspectAt: aspectsOf(<PageAspect>[wide()]),
      );
      expect(ltr[0].half, PageHalf.left);
      expect(ltr[1].half, PageHalf.right);
    });

    test('混合页序：普通页 1 条、宽页 2 条，物理页码保持不变', () {
      final map = buildVirtualPageMap(
        physicalCount: 3,
        rightToLeft: true,
        aspectAt: aspectsOf(<PageAspect>[portrait(), wide(), portrait()]),
      );
      expect(map.length, 4);
      expect(map.pages, const <VirtualPage>[
        VirtualPage(physicalIndex: 0, half: PageHalf.full),
        VirtualPage(physicalIndex: 1, half: PageHalf.right),
        VirtualPage(physicalIndex: 1, half: PageHalf.left),
        VirtualPage(physicalIndex: 2, half: PageHalf.full),
      ]);
      expect(map.firstVirtualIndexOf(1), 1);
      expect(map.virtualIndexesOf(1), <int>[1, 2]);
      expect(map.physicalIndexOf(2), 1);
      expect(map.halfOf(3), PageHalf.full);
      expect(map.physicalIndexOf(-1), -1);
      expect(map.physicalIndexOf(99), -1);
      expect(map.halfOf(99), PageHalf.full);
    });

    test('尺寸未知的页按普通页处理（不拆分）', () {
      final map = buildVirtualPageMap(
        physicalCount: 2,
        aspectAt: aspectsOf(<PageAspect>[
          const PageAspect.unknown(),
          const PageAspect(width: 0, height: 0),
        ]),
      );
      expect(map.length, 2);
      expect(map.hasSplits, isFalse);
    });

    test('forceSplit 为 true 时无视宽高比与未知尺寸强制切分每页，并仍支持临时合页与 splitEnabled 兜底', () {
      final ltr = buildVirtualPageMap(
        physicalCount: 3,
        forceSplit: true,
        aspectAt: aspectsOf(<PageAspect>[
          portrait(),
          const PageAspect.unknown(),
          wide(),
        ]),
      );
      expect(ltr.pages, const <VirtualPage>[
        VirtualPage(physicalIndex: 0, half: PageHalf.left),
        VirtualPage(physicalIndex: 0, half: PageHalf.right),
        VirtualPage(physicalIndex: 1, half: PageHalf.left),
        VirtualPage(physicalIndex: 1, half: PageHalf.right),
        VirtualPage(physicalIndex: 2, half: PageHalf.left),
        VirtualPage(physicalIndex: 2, half: PageHalf.right),
      ]);
      expect(ltr.widePhysicalIndexes, <int>{0, 1, 2});

      final rtlMerged = buildVirtualPageMap(
        physicalCount: 2,
        forceSplit: true,
        rightToLeft: true,
        mergedPhysicalIndex: 0,
        aspectAt: aspectsOf(<PageAspect>[
          portrait(),
          const PageAspect.unknown(),
        ]),
      );
      expect(rtlMerged.pages, const <VirtualPage>[
        VirtualPage(physicalIndex: 0, half: PageHalf.full),
        VirtualPage(physicalIndex: 1, half: PageHalf.right),
        VirtualPage(physicalIndex: 1, half: PageHalf.left),
      ]);
      expect(rtlMerged.isWide(0), isTrue);

      final disabled = buildVirtualPageMap(
        physicalCount: 2,
        splitEnabled: false,
        forceSplit: true,
        aspectAt: aspectsOf(<PageAspect>[portrait(), wide()]),
      );
      expect(disabled.length, 2);
      expect(disabled.hasSplits, isFalse);
    });

    test('临时合页让指定宽页回到单条 full，翻离（重建时不传）自动恢复拆分', () {
      final merged = buildVirtualPageMap(
        physicalCount: 2,
        mergedPhysicalIndex: 0,
        aspectAt: aspectsOf(<PageAspect>[wide(), wide()]),
      );
      expect(merged.pages, const <VirtualPage>[
        VirtualPage(physicalIndex: 0, half: PageHalf.full),
        VirtualPage(physicalIndex: 1, half: PageHalf.left),
        VirtualPage(physicalIndex: 1, half: PageHalf.right),
      ]);
      expect(merged.mergedPhysicalIndex, 0);
      // 判定集合不因临时合页丢失，UI 才知道该显示"合页查看"按钮。
      expect(merged.widePhysicalIndexes, <int>{0, 1});

      final restored = buildVirtualPageMap(
        physicalCount: 2,
        aspectAt: aspectsOf(<PageAspect>[wide(), wide()]),
      );
      expect(restored.length, 4);
      expect(restored.mergedPhysicalIndex, isNull);
    });

    test('自定义阈值可让更扁的图不参与拆分', () {
      const borderline = PageAspect(width: 1300, height: 1000);
      expect(
        buildVirtualPageMap(
          physicalCount: 1,
          aspectAt: aspectsOf(<PageAspect>[borderline]),
        ).length,
        2,
      );
      expect(
        buildVirtualPageMap(
          physicalCount: 1,
          wideThreshold: 1.5,
          aspectAt: aspectsOf(<PageAspect>[borderline]),
        ).length,
        1,
      );
    });

    test('resolveAdaptiveWideThreshold 针对窄开本竖版漫画下调阈值，避免 1.12–1.20 合扫漏切', () {
      // 3:5 窄开本（720×1200，ratio=0.60），含两张合扫图：1440×1200（精确 1.20）与 1380×1200（1.15）。
      final pages = <PageAspect>[
        const PageAspect(width: 720, height: 1200),
        const PageAspect(width: 720, height: 1200),
        const PageAspect(width: 1440, height: 1200),
        const PageAspect(width: 1380, height: 1200),
        const PageAspect(width: 720, height: 1200),
      ];
      final threshold = resolveAdaptiveWideThreshold(
        physicalCount: pages.length,
        aspectAt: aspectsOf(pages),
      );
      expect(threshold, closeTo(kMinAdaptiveWideThreshold, 1e-6));

      final map = buildVirtualPageMap(
        physicalCount: pages.length,
        aspectAt: aspectsOf(pages),
      );
      expect(map.widePhysicalIndexes, <int>{2, 3});
      expect(map.length, 7);

      // 临时合页后，双页模式按自适应阈值仍把 1.15 宽页单独成屏，不与相邻竖页挤在一起。
      final merged = buildVirtualPageMap(
        physicalCount: pages.length,
        mergedPhysicalIndex: 3,
        aspectAt: aspectsOf(pages),
      );
      final spreads = buildVirtualSpreads(
        map: merged,
        mode: ReadingMode.doublePage,
        wideThreshold: threshold,
        aspectAt: (int virtualIndex) {
          final vp = merged[virtualIndex];
          final raw = pages[vp.physicalIndex];
          return PageAspect(
            width: vp.half.effectiveWidth(raw.width!.round()).toDouble(),
            height: raw.height,
          );
        },
      );
      final mergedVirtual = merged.firstVirtualIndexOf(3);
      expect(spreads.firstWhere((s) => s.contains(mergedVirtual)), <int>[
        mergedVirtual,
      ]);
    });

    test('resolveAdaptiveWideThreshold 在全本合扫、方正单页或样本不足时保持默认 1.2', () {
      // 全本合扫（每页 1800×1200，中位数 1.50）：保持 1.2，所有页正常切分
      final allWide = <PageAspect>[wide(), wide(), wide(), wide()];
      expect(
        resolveAdaptiveWideThreshold(
          physicalCount: allWide.length,
          aspectAt: aspectsOf(allWide),
        ),
        kDefaultWideAspectThreshold,
      );
      expect(
        buildVirtualPageMap(
          physicalCount: allWide.length,
          aspectAt: aspectsOf(allWide),
        ).length,
        8,
      );

      // 已知尺寸不足 3 页：保持默认 1.2
      final sparse = <PageAspect>[
        const PageAspect(width: 720, height: 1200),
        const PageAspect.unknown(),
        const PageAspect(width: 1380, height: 1200),
      ];
      expect(
        resolveAdaptiveWideThreshold(
          physicalCount: sparse.length,
          aspectAt: aspectsOf(sparse),
        ),
        kDefaultWideAspectThreshold,
      );

      // 偏方正单页（950×1200，ratio=0.79）：保持默认 1.2 不下调
      final boxy = <PageAspect>[
        const PageAspect(width: 950, height: 1200),
        const PageAspect(width: 950, height: 1200),
        const PageAspect(width: 950, height: 1200),
      ];
      expect(
        resolveAdaptiveWideThreshold(
          physicalCount: boxy.length,
          aspectAt: aspectsOf(boxy),
        ),
        kDefaultWideAspectThreshold,
      );
    });
  });

  group('VirtualPageMap.resolveVirtualIndex', () {
    late VirtualPageMap map;

    setUp(() {
      map = buildVirtualPageMap(
        physicalCount: 3,
        rightToLeft: true,
        aspectAt: aspectsOf(<PageAspect>[portrait(), wide(), portrait()]),
      );
    });

    test('精确匹配期望半幅', () {
      expect(
        map.resolveVirtualIndex(physicalIndex: 1, preferredHalf: PageHalf.left),
        2,
      );
      expect(
        map.resolveVirtualIndex(
          physicalIndex: 1,
          preferredHalf: PageHalf.right,
        ),
        1,
      );
    });

    test('无期望半幅时回落该物理页首条', () {
      expect(map.resolveVirtualIndex(physicalIndex: 1), 1);
      expect(map.resolveVirtualIndex(physicalIndex: 2), 3);
    });

    test('期望半幅不存在（普通页）时回落该页唯一一条', () {
      expect(
        map.resolveVirtualIndex(physicalIndex: 0, preferredHalf: PageHalf.left),
        0,
      );
    });

    test('物理页越界时钳制，空表返回 -1', () {
      expect(map.resolveVirtualIndex(physicalIndex: 99), map.length - 1);
      expect(map.resolveVirtualIndex(physicalIndex: -5), 0);
      expect(
        buildVirtualPageMap(
          physicalCount: 0,
          aspectAt: aspectsOf(<PageAspect>[]),
        ).resolveVirtualIndex(physicalIndex: 0),
        -1,
      );
    });
  });

  group('buildVirtualSpreads', () {
    test('空表返回空列表', () {
      final map = buildVirtualPageMap(
        physicalCount: 0,
        aspectAt: aspectsOf(<PageAspect>[]),
      );
      expect(
        buildVirtualSpreads(
          map: map,
          mode: ReadingMode.paged,
          aspectAt: (_) => portrait(),
        ),
        isEmpty,
      );
    });

    test('单页模式一屏一虚拟页，宽图翻两次才走完', () {
      final map = buildVirtualPageMap(
        physicalCount: 3,
        aspectAt: aspectsOf(<PageAspect>[portrait(), wide(), portrait()]),
      );
      expect(
        buildVirtualSpreads(
          map: map,
          mode: ReadingMode.paged,
          aspectAt: (_) => portrait(),
        ),
        <List<int>>[
          <int>[0],
          <int>[1],
          <int>[2],
          <int>[3],
        ],
      );
    });

    test('双页模式：拆开的两半与相邻页配对，不再四页挤一屏', () {
      // 物理 3 页：[0] 竖页、[1] 合扫宽图（拆 2 虚拟页）、[2] 竖页。
      final map = buildVirtualPageMap(
        physicalCount: 3,
        aspectAt: aspectsOf(<PageAspect>[portrait(), wide(), portrait()]),
      );
      expect(map.length, 4);
      final spreads = buildVirtualSpreads(
        map: map,
        mode: ReadingMode.doublePage,
        // 虚拟页比例：半页是普通竖版比例。
        aspectAt: (int index) {
          final page = map[index];
          final width = page.half.effectiveWidth(page.isSplit ? 2000 : 1000);
          return PageAspect(
            width: width.toDouble(),
            height: page.isSplit ? 1500 : 1500,
          );
        },
      );
      // 封面(0) 单独 → 半页 1+2 配对 → 末页 3 单独。
      expect(spreads, <List<int>>[
        <int>[0],
        <int>[1, 2],
        <int>[3],
      ]);
      for (final spread in spreads) {
        expect(spread.length, lessThanOrEqualTo(2));
      }
    });

    test('双页模式下未拆分的宽页仍单独成屏', () {
      final map = buildVirtualPageMap(
        physicalCount: 2,
        splitEnabled: false,
        aspectAt: aspectsOf(<PageAspect>[portrait(), wide()]),
      );
      final spreads = buildVirtualSpreads(
        map: map,
        mode: ReadingMode.doublePage,
        aspectAt: (int index) => index == 1 ? wide() : portrait(),
      );
      expect(spreads, <List<int>>[
        <int>[0],
        <int>[1],
      ]);
    });

    test('双页模式 groupFrom 按虚拟页生效', () {
      final map = buildVirtualPageMap(
        physicalCount: 4,
        aspectAt: aspectsOf(<PageAspect>[
          portrait(),
          portrait(),
          portrait(),
          portrait(),
        ]),
      );
      final spreads = buildVirtualSpreads(
        map: map,
        mode: ReadingMode.doublePage,
        aspectAt: (_) => portrait(),
        groupFrom: 1,
      );
      expect(spreads, <List<int>>[
        <int>[0],
        <int>[1, 2],
        <int>[3],
      ]);
    });
  });

  group('preloadPlan 与虚拟页', () {
    test('按虚拟页分屏时预取不会漏掉另一半', () {
      final map = buildVirtualPageMap(
        physicalCount: 3,
        aspectAt: aspectsOf(<PageAspect>[portrait(), wide(), portrait()]),
      );
      final spreads = buildVirtualSpreads(
        map: map,
        mode: ReadingMode.doublePage,
        aspectAt: (_) => portrait(),
      );
      final plan = preloadPlan(
        pageIndex: 0,
        pageCount: map.length,
        spreads: spreads,
        ahead: 1,
        behind: 0,
      );
      expect(plan, <int>[1, 2]);
    });
  });
}
