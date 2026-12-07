import 'package:yomu_domain/yomu_domain.dart';
import 'package:yomu_reader/yomu_reader.dart';

/// 当前漫画的"阅读帧序列"：物理页 → 虚拟页的映射与分屏，一次算好供布局层消费。
///
/// 宽幅合扫页（`w / h > 1.2`）在开启切分时被拆成左右两张虚拟页，虚拟页即翻页粒度与
/// 进度条刻度；物理页码仍用于进度落盘、书签与分享。所有转换都收敛在这里，
/// `ReaderLayout` 只读结果、不再自己判断宽页。
final class ReaderPageSequence {
  const ReaderPageSequence({
    required this.map,
    required this.spreads,
    required this.coverSoloPhysicalIndex,
  });

  /// 物理页 → 虚拟页映射（含宽页判定与临时合页状态）。
  final VirtualPageMap map;

  /// 每屏包含的 0 基**虚拟页**下标；单页模式一屏一项，双页模式按宽页规则两两配对。
  final List<List<int>> spreads;

  /// 双页模式下被封面规则单独留在首屏的物理页下标（无则为 null）。
  ///
  /// 只在"首页不是宽页"时为 0：分屏从第 0 个虚拟页开始，别的地方不需要它。
  final int? coverSoloPhysicalIndex;

  /// 从页元数据与当前配置构建阅读帧序列。
  ///
  /// [splitEnabled] 由 `WidePageSplitMode.isActive` 决定（已含横竖屏与纵向模式判断）；
  /// [mergedPhysicalIndex] 是用户点了"合页查看"的物理页（0 基）。
  factory ReaderPageSequence.build({
    required List<PageInfo> pages,
    required ReadingMode mode,
    required bool splitEnabled,
    required bool rightToLeft,
    bool forceSplit = false,
    int? groupFrom,
    int? mergedPhysicalIndex,
  }) {
    PageAspect aspectAt(int physicalIndex) {
      if (physicalIndex < 0 || physicalIndex >= pages.length) {
        return const PageAspect.unknown();
      }
      final info = pages[physicalIndex];
      return PageAspect(
        width: info.width?.toDouble(),
        height: info.height?.toDouble(),
      );
    }

    final wideThreshold = resolveAdaptiveWideThreshold(
      physicalCount: pages.length,
      aspectAt: aspectAt,
    );

    final map = buildVirtualPageMap(
      physicalCount: pages.length,
      aspectAt: aspectAt,
      splitEnabled: splitEnabled,
      forceSplit: forceSplit,
      rightToLeft: rightToLeft,
      wideThreshold: wideThreshold,
      mergedPhysicalIndex: mergedPhysicalIndex,
    );

    // 虚拟页的"有效比例"：拆开的半页是半幅宽度，必须按半幅参与分组与排版，
    // 否则半页会被当成宽页而单屏独占。
    PageAspect virtualAspectAt(int virtualIndex) {
      if (virtualIndex < 0 || virtualIndex >= map.length) {
        return const PageAspect.unknown();
      }
      final page = map[virtualIndex];
      final raw = aspectAt(page.physicalIndex);
      final width = raw.width;
      final height = raw.height;
      if (width == null || height == null) return const PageAspect.unknown();
      return PageAspect(
        width: page.half.effectiveWidth(width.round()).toDouble(),
        height: height,
      );
    }

    final spreads = buildVirtualSpreads(
      map: map,
      mode: mode,
      aspectAt: virtualAspectAt,
      groupFrom: groupFrom,
      wideThreshold: wideThreshold,
    );

    return ReaderPageSequence(
      map: map,
      spreads: spreads,
      coverSoloPhysicalIndex:
          mode == ReadingMode.doublePage &&
              !map.isEmpty &&
              map[0].physicalIndex == 0
          ? 0
          : null,
    );
  }

  /// 虚拟页总数（= 进度条刻度数）。
  int get virtualCount => map.length;

  /// 物理页总数。
  int get physicalCount => map.physicalCount;

  bool get isEmpty => map.isEmpty;

  /// 当前是否真的发生了拆分（决定要不要显示"合页查看"与相应的页码提示）。
  bool get hasSplits => map.hasSplits;

  /// 虚拟页下标（0 基）→ 1 基物理页码。
  int physicalPageAt(int virtualIndex) {
    final index = map.physicalIndexOf(virtualIndex);
    return (index < 0 ? 0 : index) + 1;
  }

  /// 虚拟页下标（0 基）的半幅。
  PageHalf halfAt(int virtualIndex) => map.halfOf(virtualIndex);

  /// 该虚拟页是否属于被拆开的宽幅合扫页。
  bool isSplitAt(int virtualIndex) => halfAt(virtualIndex).isSplit;

  /// 该虚拟页的物理页是否是宽幅合扫页（临时合页后仍为 true）。
  bool isWidePhysicalAt(int virtualIndex) =>
      map.isWide(map.physicalIndexOf(virtualIndex));

  /// 虚拟页在屏序里的屏下标；找不到返回 -1。
  int screenIndexOf(int virtualIndex) {
    for (var i = 0; i < spreads.length; i++) {
      if (spreads[i].contains(virtualIndex)) return i;
    }
    return -1;
  }

  int get screenCount => spreads.isEmpty ? virtualCount : spreads.length;

  /// 第 [screenIndex] 屏包含的虚拟页下标（越界钳制）。
  List<int> screenAt(int screenIndex) {
    if (spreads.isEmpty) return <int>[screenIndex];
    return spreads[screenIndex.clamp(0, spreads.length - 1)];
  }

  /// 第 [screenIndex] 屏包含的 1 基物理页码（去重保序），用于保存/分享/取边色。
  List<int> physicalPagesOnScreen(int screenIndex) {
    final seen = <int>{};
    return <int>[
      for (final virtualIndex in screenAt(screenIndex))
        if (seen.add(map.physicalIndexOf(virtualIndex)))
          map.physicalIndexOf(virtualIndex) + 1,
    ];
  }
}
