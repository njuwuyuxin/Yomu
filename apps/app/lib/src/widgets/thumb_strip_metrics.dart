import 'dart:ui' show lerpDouble;

import 'package:yomu_design_system/yomu_design_system.dart';

/// 缩略图滑条的纯几何：两档缩放的插值、条目尺寸、居中与锚点守恒。
///
/// 从 `ReaderThumbnailStrip` 里抽出来（UI-P1-2）：这部分只需要"展开进度 t、
/// 视口宽度、屏数、滚动位置"这几个数，与 Widget 树无关，因而可以脱离
/// `pumpWidget` 直接单测。Widget 那边只负责把滚动控制器的位置喂进来。
final class ThumbStripMetrics {
  const ThumbStripMetrics({
    required this.screenCount,
    required this.viewport,
    required this.progress,
  });

  /// 一屏一条缩略图（双页跨页算一屏）。
  final int screenCount;

  /// 视口宽度（逻辑像素）。
  final double viewport;

  /// 两档缩放进度：0 = 紧凑档，1 = 放大档。
  final double progress;

  /// 展开进度会被夹到 0..1：弹簧动画偶尔会过冲到范围外。
  double get t => progress.clamp(0.0, 1.0);

  double get thumbWidth =>
      lerpDouble(AppSizes.thumb.width, AppSizes.thumbExpanded.width, t)!;

  double get thumbHeight =>
      lerpDouble(AppSizes.thumb.height, AppSizes.thumbExpanded.height, t)!;

  double get gap => lerpDouble(AppSpacing.xs, AppSpacing.sm, t)!;

  /// 单条目占位（缩略图 + 间距），`ListView` 的 `itemExtent` 就是它。
  double get extent => thumbWidth + gap;

  double get stripHeight => lerpDouble(
    AppSizes.thumbStripHeight,
    AppSizes.thumbStripExpandedHeight,
    t,
  )!;

  /// 滚动上限：内容比视口短时为 0。
  double get maxScrollExtent =>
      (screenCount * extent - viewport).clamp(0.0, double.infinity);

  /// 让第 [index] 屏居中的滚动位置。
  double offsetForCentered(double index) {
    final target = index * extent - (viewport - thumbWidth) / 2;
    return target.clamp(0.0, maxScrollExtent);
  }

  /// 把当前滚动位置换算成"逻辑条目下标 + 视口内相对位置"。
  ///
  /// 相对位置 `screenFraction` 是 0..1：0 = 条目贴视口左缘，1 = 贴右缘。
  /// 缩放过程中用它锚定画面，避免 `itemExtent` 变化导致列表横向漂移。
  ({double item, double screenFraction}) anchorAt({
    required double offset,
    required double maxExtent,
    required int centeredIndex,
  }) {
    if (viewport <= 0) {
      return (item: centeredIndex.toDouble(), screenFraction: 0.5);
    }
    final half = viewport / 2;
    final double fraction;
    if (maxExtent <= 0) {
      fraction = 0.0;
    } else if (offset < half) {
      fraction = (offset / half) * 0.5;
    } else if (maxExtent - offset < half) {
      fraction = 1.0 - ((maxExtent - offset) / half) * 0.5;
    } else {
      fraction = 0.5;
    }
    return (
      item: (offset + fraction * viewport) / extent,
      screenFraction: fraction,
    );
  }

  /// 锚点在新尺寸下对应的滚动位置（缩放过程中保持画面不跳）。
  double offsetForAnchor(({double item, double screenFraction}) anchor) {
    final target = anchor.item * extent - anchor.screenFraction * viewport;
    return target.clamp(0.0, maxScrollExtent);
  }

  /// 滚动位置正对着的屏下标（拖动时用它报触感）。
  int centeredIndexAt(double offset) {
    if (screenCount <= 0) return 0;
    final center = (offset + (viewport - thumbWidth) / 2) / extent;
    return center.round().clamp(0, screenCount - 1);
  }
}
