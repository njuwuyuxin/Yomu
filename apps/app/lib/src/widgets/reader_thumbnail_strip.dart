import 'dart:async';

import 'package:flutter/physics.dart' show SpringSimulation;
import 'package:yomu_design_system/yomu_design_system.dart';
import 'package:yomu/l10n/app_localizations.dart';
import 'package:yomu/src/features/reader/reader_layout.dart';
import 'package:yomu/src/widgets/page_thumbnail.dart';
import 'package:yomu/src/widgets/reader_palette.dart';
import 'package:yomu/src/widgets/thumb_strip_metrics.dart';
import 'package:material_ui/material_ui.dart';

part 'reader_thumbnail_strip_item.dart';

/// 底栏上方的横向页缩略图滑条（UI-P1-2）。
///
/// 支持紧凑 / 放大两档缩略图尺寸：在滑条上**上滑**平滑放大（单张更大、一行显示更少），
/// **下滑**平滑缩回紧凑档；拖动与松手落位全程以当前居中页为锚点，不左右跳动。
///
/// 三条约束：
/// - **按屏分组**：双页模式下一条缩略图代表一跨页，和翻页粒度一致（见 [ReaderLayout.screenAt]）；
/// - **懒加载**：`ListView.builder` + 固定 `itemExtent`，只有可见范围内的实例会被构建；
/// - **方向镜像**：RTL 用 `reverse: true`，起点在右侧，和翻页方向一致。
///
/// 几何计算全部交给 [ThumbStripMetrics]（纯值对象，可脱离 Widget 树单测）。
class ReaderThumbnailStrip extends StatefulWidget {
  const ReaderThumbnailStrip({
    required this.bookId,
    required this.layout,
    required this.palette,
    required this.onJump,
    this.onGroupFrom,
    this.onSharePage,
    this.rightToLeft = false,
    super.key,
  });

  final String bookId;
  final ReaderLayout layout;
  final ReaderPalette palette;

  /// 点了某一屏：回调 1 基**虚拟页**（和翻页/滑杆同一口径）。
  final ValueChanged<int> onJump;

  /// 双页模式长按某一屏："从这一页开始重新配对"（UI-P3-5）。
  final ValueChanged<int>? onGroupFrom;

  /// 长按某一屏分享该页（UI-P3-6）。
  final Future<void> Function(int page)? onSharePage;

  final bool rightToLeft;

  @override
  State<ReaderThumbnailStrip> createState() => _ReaderThumbnailStripState();
}

class _ReaderThumbnailStripState extends State<ReaderThumbnailStrip>
    with SingleTickerProviderStateMixin {
  final ScrollController _controller = ScrollController();

  /// 两档缩放进度：0 = 紧凑档，1 = 放大档。
  late final AnimationController _expand = AnimationController(vsync: this)
    ..addListener(_onExpandTick);

  /// 视口宽度：居中偏移要它才能算（`LayoutBuilder` 里缓存）。
  double _viewport = 0;

  /// 上一次自动居中到的下标；当前页变了就重新居中。
  int _centered = 0;

  /// 上一次触发触感反馈的下标（拖动时每经过一屏振一次）。
  int _haptic = -1;

  /// 当前是否处于放大档（供松手判定是否切换档位并触发触感）。
  bool _expanded = false;

  /// 缩放过程中锁定的逻辑位置锚点，避免 `itemExtent` 变化时列表横向漂移。
  ({double item, double screenFraction})? _resizeAnchor;

  static const double _kFlingVelocity = 250;

  ThumbStripMetrics get _metrics => ThumbStripMetrics(
    screenCount: widget.layout.screenCount,
    viewport: _viewport,
    progress: _expand.value,
  );

  @override
  void initState() {
    super.initState();
    _centered = widget.layout.screenIndex;
    _scheduleCenter();
  }

  @override
  void didUpdateWidget(ReaderThumbnailStrip oldWidget) {
    super.didUpdateWidget(oldWidget);
    final index = widget.layout.screenIndex;
    if (index == _centered) return;
    _centered = index;
    _scheduleCenter();
  }

  @override
  void dispose() {
    _expand.dispose();
    _controller.dispose();
    super.dispose();
  }

  void _onExpandTick() {
    setState(() {});
    _syncAnchor();
  }

  void _syncAnchor() {
    final anchor = _resizeAnchor;
    if (anchor == null || !_controller.hasClients || _viewport <= 0) return;
    final target = _metrics.offsetForAnchor(anchor);
    if (target <= _controller.position.maxScrollExtent) {
      _controller.jumpTo(target);
      return;
    }
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_controller.hasClients) return;
      final current = _resizeAnchor;
      if (current != null) {
        _controller.jumpTo(_metrics.offsetForAnchor(current));
      }
    });
  }

  ({double item, double screenFraction}) _captureAnchor() => _metrics.anchorAt(
    offset: _controller.hasClients ? _controller.offset : 0,
    maxExtent: _controller.hasClients
        ? _controller.position.maxScrollExtent
        : 0,
    centeredIndex: _centered,
  );

  void _scheduleCenter() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _centerTo(_centered, animate: false);
    });
  }

  void _centerTo(int index, {required bool animate}) {
    if (!_controller.hasClients || _viewport <= 0) return;
    final target = _metrics.offsetForCentered(index.toDouble());
    final motion = AppMotion.of(context);
    if (!animate || !motion.enabled) {
      _controller.jumpTo(target);
      return;
    }
    unawaited(
      _controller.animateTo(
        target,
        duration: motion.standard,
        curve: motion.standardCurve,
      ),
    );
  }

  void _onVerticalDragStart(DragStartDetails _) {
    _expand.stop();
    _resizeAnchor = _captureAnchor();
  }

  void _onVerticalDragUpdate(DragUpdateDetails details) {
    const span = AppSizes.thumbStripExpandedHeight - AppSizes.thumbStripHeight;
    if (span <= 0) return;
    _expand.value = (_expand.value - details.delta.dy / span).clamp(0.0, 1.0);
  }

  void _onVerticalDragEnd(DragEndDetails details) {
    final velocity = details.primaryVelocity ?? 0;
    final targetExpanded = velocity < -_kFlingVelocity
        ? true
        : (velocity > _kFlingVelocity ? false : _expand.value >= 0.5);
    _settleExpand(targetExpanded, velocityPx: -velocity);
  }

  void _onVerticalDragCancel() => _settleExpand(_expand.value >= 0.5);

  void _toggleExpanded() {
    _resizeAnchor = _captureAnchor();
    _settleExpand(!_expanded);
  }

  void _settleExpand(bool targetExpanded, {double velocityPx = 0}) {
    if (targetExpanded != _expanded) {
      _expanded = targetExpanded;
      unawaited(AppHaptics.selection());
    }
    final target = targetExpanded ? 1.0 : 0.0;
    final motion = AppMotion.of(context);
    if (!motion.enabled) {
      _expand.value = target;
      _syncAnchor();
      _resizeAnchor = null;
      return;
    }
    const span = AppSizes.thumbStripExpandedHeight - AppSizes.thumbStripHeight;
    final sim = SpringSimulation(
      motion.snappy,
      _expand.value,
      target,
      span > 0 ? velocityPx / span : 0.0,
    );
    unawaited(
      _expand.animateWith(sim).whenComplete(() {
        if (mounted) _resizeAnchor = null;
      }),
    );
  }

  bool _onScroll(ScrollNotification notification) {
    if (notification is! ScrollUpdateNotification) return false;
    if (notification.dragDetails == null || _viewport <= 0) return false;
    final index = _metrics.centeredIndexAt(notification.metrics.pixels);
    if (index == _haptic) return false;
    _haptic = index;
    unawaited(AppHaptics.selection());
    return false;
  }

  /// 缩略图角标：这一屏覆盖的 1 基**虚拟页**区间。
  ///
  /// 与翻页粒度一致：宽幅合扫页拆开后同一张物理页会出现两条缩略图，角标要能区分左右。
  String _label(List<int> pages) => pages.length > 1
      ? '${pages.first + 1}–${pages.last + 1}'
      : '${pages.first + 1}';

  @override
  Widget build(BuildContext context) {
    final layout = widget.layout;
    final metrics = _metrics;
    final thumbW = metrics.thumbWidth;
    final thumbH = metrics.thumbHeight;
    final gap = metrics.gap;
    final cacheWidth =
        (AppSizes.thumbExpanded.width * MediaQuery.devicePixelRatioOf(context))
            .round();
    return GestureDetector(
      key: const Key('reader-thumb-resize-area'),
      behavior: HitTestBehavior.translucent,
      onVerticalDragStart: _onVerticalDragStart,
      onVerticalDragUpdate: _onVerticalDragUpdate,
      onVerticalDragEnd: _onVerticalDragEnd,
      onVerticalDragCancel: _onVerticalDragCancel,
      child: SizedBox(
        height: metrics.stripHeight,
        child: Column(
          children: <Widget>[
            _StripGrabber(palette: widget.palette, onTap: _toggleExpanded),
            Expanded(
              child: LayoutBuilder(
                builder: (BuildContext context, BoxConstraints constraints) {
                  _viewport = constraints.maxWidth;
                  return NotificationListener<ScrollNotification>(
                    onNotification: _onScroll,
                    child: ListView.builder(
                      key: const Key('reader-thumb-strip'),
                      controller: _controller,
                      scrollDirection: Axis.horizontal,
                      reverse: widget.rightToLeft,
                      itemExtent: thumbW + gap,
                      padding: EdgeInsets.zero,
                      itemCount: layout.screenCount,
                      itemBuilder: (BuildContext context, int index) {
                        final pages = layout.screenAt(index);
                        // 缩略图画这一屏首张物理页；跳转用**虚拟页**下标，才能落到这一屏。
                        final first = pages.first;
                        final physicalPage = layout.sequence.physicalPageAt(
                          first,
                        );
                        return _StripThumb(
                          key: Key('reader-thumb-$physicalPage'),
                          bookId: widget.bookId,
                          page: physicalPage,
                          label: _label(pages),
                          current: index == layout.screenIndex,
                          palette: widget.palette,
                          width: thumbW,
                          height: thumbH,
                          horizontalPadding: gap / 2,
                          cacheWidth: cacheWidth,
                          onTap: () => widget.onJump(first + 1),
                          onLongPress:
                              widget.onSharePage == null &&
                                  widget.onGroupFrom == null
                              ? null
                              : () => _showThumbnailPageActions(
                                  context,
                                  palette: widget.palette,
                                  page: physicalPage,
                                  onSharePage: widget.onSharePage,
                                  onGroupFrom: widget.onGroupFrom,
                                ),
                        );
                      },
                    ),
                  );
                },
              ),
            ),
          ],
        ),
      ),
    );
  }
}
