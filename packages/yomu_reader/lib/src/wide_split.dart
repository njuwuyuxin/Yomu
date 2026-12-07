/// 宽幅合扫页虚拟切分（Split Wide Pages）与临时合页的纯逻辑。
///
/// 本地单行本扫图常把左右两页合扫进一张宽幅单图（横向 `w / h > 1.2`）。若按物理页
/// 阅读：单页模式一次翻走的是两页；双页模式会在同一屏里摊开四页（两张合扫图并排）；
/// 进度条也永远对不上"翻了几次"。因此开启该功能后，把这类宽图沿中线拆成两个
/// **虚拟页**（左半 / 右半，绘制时按源矩形裁切，不重编码像素）：
///
/// - 每张虚拟页就是一次翻页、一个进度条刻度，读起来和普通单页漫画一致；
/// - 虚拟页仍记得自己的物理页（[VirtualPage.physicalIndex]），进度落盘、书签、
///   封面与分享等对外语义一律回写到物理页；
/// - 双页模式按虚拟页两两配对，合扫宽图的左右两半自然落在同一屏，视觉上仍是
///   一整幅跨页，不会出现四页挤在一起；
/// - 需要整幅欣赏跨页插画时，用 [VirtualPageMap.mergedPhysicalIndex] 让当前物理页
///   临时合页（该页只剩一条 [PageHalf.full] 记录）。
library;

import 'package:yomu_reader/src/layout.dart';
import 'package:yomu_reader/src/spreads.dart';

/// 宽幅合扫页切分策略。
enum WidePageSplitMode {
  /// 关闭：宽页保持整张缩放显示，虚拟页与物理页一一对应。
  off,

  /// 仅竖屏自动切分：仅竖屏时按宽页宽高比自动拆分，横屏保留完整跨页。
  autoPortrait,

  /// 横竖屏均自动切分：无论横竖屏都按宽页宽高比自动拆分。
  ///
  /// 保留 `always` 枚举名以兼容既有偏好存档 JSON。
  always,

  /// 始终切分（强制兜底）：不论宽高比条件是否满足或尺寸是否已知，
  /// 强制将每一页从中间一分为二（纵向滚动模式仍不切分，单页仍支持临时合页）。
  force,
}

extension WidePageSplitModeX on WidePageSplitMode {
  /// 当前模式与屏幕方向下是否激活拆分。
  ///
  /// 纵向滚动模式永不拆分：条漫没有"一次翻一页"的粒度，拆开只会打断连续阅读。
  bool isActive({required ReadingMode mode, required bool landscape}) {
    if (mode == ReadingMode.verticalScroll) return false;
    return switch (this) {
      WidePageSplitMode.off => false,
      WidePageSplitMode.autoPortrait => !landscape,
      WidePageSplitMode.always => true,
      WidePageSplitMode.force => true,
    };
  }

  /// 是否强制将所有物理页一分为二（跳过宽高比与尺寸未知判定）。
  bool get forceAll => this == WidePageSplitMode.force;
}

/// 单页绘制时的水平半幅裁切区域。
enum PageHalf { full, left, right }

extension PageHalfX on PageHalf {
  bool get isSplit => this != PageHalf.full;

  /// 返回在原图宽度坐标系中的水平裁切区间 `[left, right]`（范围 0..1）。
  ({double left, double right}) get horizontalFraction => switch (this) {
    PageHalf.full => (left: 0.0, right: 1.0),
    PageHalf.left => (left: 0.0, right: 0.5),
    PageHalf.right => (left: 0.5, right: 1.0),
  };

  /// 计算切分后的逻辑宽度（用于布局与缩放计算）。
  ///
  /// 奇数宽度按"左半向上取整、右半向下取整"分配，两半之和严格等于原宽：
  /// 双页模式下同一张宽图的两半并排时不会因取整多出 1px 接缝。
  int effectiveWidth(int rawWidth) {
    if (this == PageHalf.full || rawWidth <= 1) return rawWidth;
    final right = rawWidth ~/ 2;
    return this == PageHalf.left ? rawWidth - right : right;
  }

  /// 同一张宽图的另一半。
  PageHalf get opposite => switch (this) {
    PageHalf.full => PageHalf.full,
    PageHalf.left => PageHalf.right,
    PageHalf.right => PageHalf.left,
  };
}

/// 一个虚拟阅读页：宽图被拆开时同一个物理页会出现两条（左右各一）。
final class VirtualPage {
  const VirtualPage({required this.physicalIndex, required this.half});

  /// 0 基物理页索引。
  final int physicalIndex;

  /// 水平裁切半幅；未拆分的普通页为 [PageHalf.full]。
  final PageHalf half;

  /// 1 基物理页码（进度落盘、书签与同步始终回写这个值）。
  int get physicalNumber => physicalIndex + 1;

  bool get isSplit => half.isSplit;

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      (other is VirtualPage &&
          other.physicalIndex == physicalIndex &&
          other.half == half);

  @override
  int get hashCode => Object.hash(physicalIndex, half);

  @override
  String toString() =>
      'VirtualPage(physical: $physicalNumber, half: ${half.name})';
}

/// 物理页 ↔ 虚拟页的双向映射表。
///
/// 不变量：
/// - [pages] 按阅读顺序排列，每个物理页至少一条记录；
/// - 未拆分 / 临时合页的物理页恰好 1 条 [PageHalf.full]；
/// - 拆分的物理页恰好 2 条：`RTL` 先右后左，`LTR` 先左后右。
final class VirtualPageMap {
  VirtualPageMap._({
    required List<VirtualPage> pages,
    required this.widePhysicalIndexes,
    required this.mergedPhysicalIndex,
    required this.physicalCount,
  }) : pages = List<VirtualPage>.unmodifiable(pages);

  /// 恒等映射（不拆分时虚拟页 == 物理页）。
  factory VirtualPageMap.identity(int physicalCount) {
    final count = physicalCount < 0 ? 0 : physicalCount;
    return VirtualPageMap._(
      pages: <VirtualPage>[
        for (var i = 0; i < count; i++)
          VirtualPage(physicalIndex: i, half: PageHalf.full),
      ],
      widePhysicalIndexes: const <int>{},
      mergedPhysicalIndex: null,
      physicalCount: count,
    );
  }

  /// 按阅读顺序排列的虚拟页。
  final List<VirtualPage> pages;

  /// 被判为"两页合扫"的物理页（0 基）；临时合页后仍保留原判定。
  final Set<int> widePhysicalIndexes;

  /// 用户临时合页查看的物理页（0 基）；未合页为 null。
  final int? mergedPhysicalIndex;

  /// 物理页总数。
  final int physicalCount;

  int get length => pages.length;

  bool get isEmpty => pages.isEmpty;

  bool get isNotEmpty => pages.isNotEmpty;

  /// 是否真的发生了拆分（虚拟页数多于物理页数）。
  bool get hasSplits => pages.length > physicalCount;

  VirtualPage operator [](int virtualIndex) => pages[virtualIndex];

  /// 虚拟页下标（0 基）→ 物理页下标；越界返回 -1。
  int physicalIndexOf(int virtualIndex) =>
      virtualIndex < 0 || virtualIndex >= pages.length
      ? -1
      : pages[virtualIndex].physicalIndex;

  /// 虚拟页下标（0 基）→ 半幅；越界返回 [PageHalf.full]。
  PageHalf halfOf(int virtualIndex) =>
      virtualIndex < 0 || virtualIndex >= pages.length
      ? PageHalf.full
      : pages[virtualIndex].half;

  /// 物理页下标（0 基）的首个虚拟页下标；未找到返回 -1。
  int firstVirtualIndexOf(int physicalIndex) {
    for (var i = 0; i < pages.length; i++) {
      final current = pages[i].physicalIndex;
      if (current == physicalIndex) return i;
      if (current > physicalIndex) return -1;
    }
    return -1;
  }

  /// 物理页下标（0 基）的全部虚拟页下标（可能为空）。
  List<int> virtualIndexesOf(int physicalIndex) => <int>[
    for (var i = 0; i < pages.length; i++)
      if (pages[i].physicalIndex == physicalIndex) i,
  ];

  /// 该物理页是否被判为宽幅合扫页。
  bool isWide(int physicalIndex) => widePhysicalIndexes.contains(physicalIndex);

  /// 按物理页与期望半幅定位虚拟页下标（0 基）。
  ///
  /// 找不到期望半幅（如临时合页、或该页并非宽页）时回落到该物理页首条；
  /// 物理页也找不到时钳制到合法范围。空表返回 -1。
  int resolveVirtualIndex({
    required int physicalIndex,
    PageHalf? preferredHalf,
  }) {
    if (pages.isEmpty) return -1;
    if (preferredHalf != null && preferredHalf.isSplit) {
      for (var i = 0; i < pages.length; i++) {
        if (pages[i].physicalIndex == physicalIndex &&
            pages[i].half == preferredHalf) {
          return i;
        }
      }
    }
    final first = firstVirtualIndexOf(physicalIndex);
    if (first >= 0) return first;
    return physicalIndex.clamp(0, pages.length - 1);
  }

  @override
  String toString() =>
      'VirtualPageMap(physical: $physicalCount, virtual: ${pages.length}, '
      'wide: ${widePhysicalIndexes.length}, merged: $mergedPhysicalIndex)';
}

/// 自适应宽页判定阈值的安全下限：保证竖版或接近正方形的单页永远不被误切。
const double kMinAdaptiveWideThreshold = 1.08;

/// 触发全书相对宽高比自适应所需的最少已知尺寸页数。
const int kMinSamplesForAdaptiveWideThreshold = 3;

/// 基于整本书已知页的宽高比分布推导宽页判定阈值。
///
/// - 窄开本/常规竖版漫画（已知页宽高比中位数较低，如 `720×1200` 单页对应 `1440×1200` 合扫图，
///   `w / h ≈ 1.12–1.20`）按 `R_median × 1.6` 自适应下调并钳制在
///   `[kMinAdaptiveWideThreshold, fallback]`，避免略低于或等于 `1.2` 的合扫宽图漏切；
/// - 整本均为合扫宽图（`R_median ≥ 0.75`）或已知样本不足时保持 [fallback]，确保全本合扫正常切分。
double resolveAdaptiveWideThreshold({
  required int physicalCount,
  required PageAspect Function(int physicalIndex) aspectAt,
  double fallback = kDefaultWideAspectThreshold,
}) {
  if (physicalCount < kMinSamplesForAdaptiveWideThreshold) return fallback;
  final ratios = <double>[];
  for (var i = 0; i < physicalCount; i++) {
    final r = aspectAt(i).ratio;
    if (r != null) ratios.add(r);
  }
  if (ratios.length < kMinSamplesForAdaptiveWideThreshold) return fallback;
  ratios.sort();
  final mid = ratios.length ~/ 2;
  final median = ratios.length.isOdd
      ? ratios[mid]
      : (ratios[mid - 1] + ratios[mid]) / 2;
  if (median >= fallback / 1.6) return fallback;
  final adaptive = median * 1.6;
  if (adaptive <= kMinAdaptiveWideThreshold) return kMinAdaptiveWideThreshold;
  return adaptive < fallback ? adaptive : fallback;
}

/// 构建物理页 → 虚拟页映射。
///
/// [splitEnabled] 为 false（开关关闭 / 当前形态不需要拆分）时返回恒等映射；
/// [forceSplit] 为 true 时跳过宽高比判定，强制将每个物理页一分为二（仍受 [splitEnabled] 与 [mergedPhysicalIndex] 约束）；
/// [mergedPhysicalIndex] 指定的物理页即使被判为宽页或强制切分也保持整幅；
/// [wideThreshold] 未显式指定时按全书已知页宽高比自动通过 [resolveAdaptiveWideThreshold] 推导。
VirtualPageMap buildVirtualPageMap({
  required int physicalCount,
  required PageAspect Function(int physicalIndex) aspectAt,
  bool splitEnabled = true,
  bool forceSplit = false,
  bool rightToLeft = false,
  double? wideThreshold,
  int? mergedPhysicalIndex,
}) {
  if (physicalCount <= 0 || !splitEnabled) {
    return VirtualPageMap.identity(physicalCount);
  }

  final threshold =
      wideThreshold ??
      resolveAdaptiveWideThreshold(
        physicalCount: physicalCount,
        aspectAt: aspectAt,
      );

  final pages = <VirtualPage>[];
  final wide = <int>{};
  for (var i = 0; i < physicalCount; i++) {
    if (!forceSplit && !aspectAt(i).isWide(threshold)) {
      pages.add(VirtualPage(physicalIndex: i, half: PageHalf.full));
      continue;
    }
    wide.add(i);
    if (i == mergedPhysicalIndex) {
      pages.add(VirtualPage(physicalIndex: i, half: PageHalf.full));
      continue;
    }
    if (rightToLeft) {
      pages.add(VirtualPage(physicalIndex: i, half: PageHalf.right));
      pages.add(VirtualPage(physicalIndex: i, half: PageHalf.left));
    } else {
      pages.add(VirtualPage(physicalIndex: i, half: PageHalf.left));
      pages.add(VirtualPage(physicalIndex: i, half: PageHalf.right));
    }
  }
  return VirtualPageMap._(
    pages: pages,
    widePhysicalIndexes: Set<int>.unmodifiable(wide),
    mergedPhysicalIndex: mergedPhysicalIndex,
    physicalCount: physicalCount,
  );
}

/// 把每屏要显示的虚拟页分组（元素为 0 基虚拟页下标）。
///
/// - 非双页模式：一屏一虚拟页（宽图拆开后自然就是"翻半页"）；
/// - 双页模式：直接对虚拟页套用宽页规则。拆开的半页是普通竖版比例，会与相邻页
///   两两配对，于是"两张合扫图"变成两屏、每屏两页，而不是四页挤在一屏；
///   真正没被拆分的宽页（开关关闭 / 临时合页）仍单独成屏。
///
/// [aspectAt] 接收**虚拟页下标**，返回该虚拟页的比例：拆分的半页必须返回半幅比例
/// （宽度取 `half.effectiveWidth(physicalWidth)`），否则半页会被当成宽页而单屏独占。
List<List<int>> buildVirtualSpreads({
  required VirtualPageMap map,
  required ReadingMode mode,
  required PageAspect Function(int virtualIndex) aspectAt,
  int? groupFrom,
  bool coverSolo = true,
  double wideThreshold = kDefaultWideAspectThreshold,
}) {
  if (map.isEmpty) return const <List<int>>[];
  if (mode != ReadingMode.doublePage) {
    return List<List<int>>.unmodifiable(<List<int>>[
      for (var i = 0; i < map.length; i++) <int>[i],
    ]);
  }
  return buildSpreads(
    pageCount: map.length,
    aspectAt: aspectAt,
    coverSolo: coverSolo,
    groupFrom: groupFrom,
    wideThreshold: wideThreshold,
  );
}
