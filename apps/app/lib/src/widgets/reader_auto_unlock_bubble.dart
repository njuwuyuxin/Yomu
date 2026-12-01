import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:yomu/l10n/app_localizations.dart';
import 'package:yomu/src/providers/reader_providers.dart';
import 'package:yomu/src/widgets/reader_palette.dart';
import 'package:yomu_design_system/yomu_design_system.dart';

/// 加密漫画自动解锁后在阅读器底部短暂浮现的胶囊气泡提示。
///
/// 仅对通过密码词典 / 文件名提示 / 同目录密码 / 单书记忆自动解锁的本地加密漫画展示一次：
/// - 等待阅读器路由转场落定后再从 `opacity = 0` 平滑淡入上浮（`AppMotion.standard`）；
/// - 停留 [displayDuration] 后以完全对称的时长与位移淡出下沉并卸载；
/// - 全程 [IgnorePointer] 不阻塞翻页手势；配色跟随阅读器 [palette]，墨水屏与「减少动态效果」下瞬切无残影。
class ReaderAutoUnlockBubble extends ConsumerStatefulWidget {
  const ReaderAutoUnlockBubble({
    required this.bookQuery,
    required this.palette,
    required this.chromeVisible,
    this.displayDuration = const Duration(milliseconds: 2600),
    super.key,
  });

  final ReaderBookQuery bookQuery;
  final ReaderPalette palette;
  final bool chromeVisible;
  final Duration displayDuration;

  @override
  ConsumerState<ReaderAutoUnlockBubble> createState() =>
      _ReaderAutoUnlockBubbleState();
}

class _ReaderAutoUnlockBubbleState extends ConsumerState<ReaderAutoUnlockBubble>
    with SingleTickerProviderStateMixin {
  AnimationController? _controller;
  Animation<double>? _curve;
  Animation<double>? _routeAnimation;
  Timer? _dismissTimer;
  bool _scheduled = false;
  bool _entered = false;
  bool _dismissed = false;

  void _ensureController(AppMotion motion) {
    if (_controller != null) return;
    final ctrl = AnimationController(vsync: this, duration: motion.standard);
    _controller = ctrl;
    _curve = CurvedAnimation(
      parent: ctrl,
      curve: motion.standardCurve,
      reverseCurve: motion.exitCurve,
    );
    ctrl.addStatusListener((AnimationStatus status) {
      if (status == AnimationStatus.dismissed && _entered && mounted) {
        setState(() => _dismissed = true);
      }
    });
  }

  void _scheduleEnter(BuildContext context, AppMotion motion) {
    if (_scheduled) return;
    _scheduled = true;
    _ensureController(motion);

    if (!motion.enabled) {
      _entered = true;
      _controller!.value = 1;
      _startDismissTimer();
      return;
    }

    final routeAnim = ModalRoute.of(context)?.animation;
    if (routeAnim != null && !routeAnim.isCompleted) {
      _routeAnimation = routeAnim;
      routeAnim.addStatusListener(_onRouteAnimationStatus);
      return;
    }

    // 在首帧以 opacity = 0 绘制后再启动 forward()，确保淡入动效完整可见。
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _beginEnter();
    });
  }

  void _onRouteAnimationStatus(AnimationStatus status) {
    if (status == AnimationStatus.completed) {
      _detachRouteListener();
      if (mounted) _beginEnter();
    }
  }

  void _detachRouteListener() {
    _routeAnimation?.removeStatusListener(_onRouteAnimationStatus);
    _routeAnimation = null;
  }

  void _beginEnter() {
    if (_entered || _dismissed || !mounted) return;
    _entered = true;
    final ctrl = _controller;
    if (ctrl == null) return;
    unawaited(ctrl.forward());
    _startDismissTimer();
  }

  void _startDismissTimer() {
    _dismissTimer?.cancel();
    final hold =
        (_controller?.duration ?? Duration.zero) + widget.displayDuration;
    _dismissTimer = Timer(hold, _startDismiss);
  }

  void _startDismiss() {
    if (!mounted || _dismissed) return;
    final motion = AppMotion.of(context);
    final ctrl = _controller;
    if (ctrl == null || !motion.enabled) {
      setState(() => _dismissed = true);
      return;
    }
    unawaited(ctrl.reverse());
  }

  @override
  void dispose() {
    _detachRouteListener();
    _dismissTimer?.cancel();
    _controller?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (_dismissed) return const SizedBox.shrink();
    final shouldShow =
        ref.watch(readerAutoUnlockedHintProvider(widget.bookQuery)).value ??
        false;
    if (!shouldShow && !_scheduled) return const SizedBox.shrink();

    final motion = AppMotion.of(context);
    if (shouldShow && !_scheduled) {
      _scheduleEnter(context, motion);
    }
    _ensureController(motion);

    final insets = MediaQuery.viewPaddingOf(context);
    final bottomOffset = widget.chromeVisible
        ? insets.bottom + AppSizes.minTouch * 4 + AppSpacing.md
        : insets.bottom + AppSpacing.lg;
    final l10n = AppLocalizations.of(context);
    final bubbleTheme = widget.palette.isEink
        ? AppTheme.eink()
        : AppTheme.dark();

    final content = Padding(
      padding: const EdgeInsets.symmetric(
        horizontal: AppSpacing.md,
        vertical: AppSpacing.sm,
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          Icon(
            Icons.lock_open_rounded,
            size: AppSizes.iconSm,
            color: widget.palette.foreground,
          ),
          const SizedBox(width: AppSpacing.xs),
          Flexible(
            child: Text(
              l10n.readerSmartUnlockedHint,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: AppTypography.of(context).caption
                  .copyWith(color: widget.palette.foreground),
            ),
          ),
        ],
      ),
    );

    return Positioned(
      left: insets.left + AppSpacing.md,
      right: insets.right + AppSpacing.md,
      bottom: bottomOffset,
      child: IgnorePointer(
        child: Center(
          child: Theme(
            data: bubbleTheme,
            child: AnimatedBuilder(
              animation: _curve!,
              child: content,
              builder: (BuildContext context, Widget? child) {
                final t = _curve!.value.clamp(0.0, 1.0);
                return Transform.translate(
                  offset: Offset(0, AppSpacing.sm * (1 - t)),
                  child: GlassSurface(
                    key: const Key('reader-smart-unlock-bubble'),
                    kind: AppMaterialKind.bar,
                    shape: const StadiumBorder(),
                    opacity: t,
                    child: child!,
                  ),
                );
              },
            ),
          ),
        ),
      ),
    );
  }
}
