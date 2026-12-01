import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:yomu/l10n/app_localizations.dart';
import 'package:yomu/src/providers/reader_providers.dart';
import 'package:yomu/src/widgets/reader_palette.dart';
import 'package:yomu_design_system/yomu_design_system.dart';

/// 加密漫画自动解锁后在阅读器底部短暂浮现的胶囊气泡提示。
///
/// 仅对通过密码词典 / 文件名提示 / 同目录密码 / 单书记忆自动解锁的本地加密漫画展示一次，
/// 全程 [IgnorePointer] 不阻塞翻页手势；配色跟随阅读器 [palette]（普通设备深色毛玻璃，墨水屏纸底黑字），
/// 墨水屏与「减少动态效果」下瞬切无残影。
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
  Timer? _dismissTimer;
  bool _triggered = false;
  bool _dismissed = false;

  void _ensureController(AppMotion motion) {
    if (_controller != null) return;
    final ctrl = AnimationController(vsync: this, duration: motion.quick);
    _controller = ctrl;
    _curve = CurvedAnimation(
      parent: ctrl,
      curve: motion.standardCurve,
      reverseCurve: motion.exitCurve,
    );
    ctrl.addStatusListener((AnimationStatus status) {
      if (status == AnimationStatus.dismissed && _triggered && mounted) {
        setState(() => _dismissed = true);
      }
    });
  }

  void _trigger(AppMotion motion) {
    if (_triggered) return;
    _triggered = true;
    _ensureController(motion);
    if (motion.enabled) {
      unawaited(_controller!.forward());
    } else {
      _controller!.value = 1;
    }
    _dismissTimer?.cancel();
    _dismissTimer = Timer(widget.displayDuration, _startDismiss);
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
    if (!shouldShow && !_triggered) return const SizedBox.shrink();

    final motion = AppMotion.of(context);
    if (shouldShow && !_triggered) {
      _trigger(motion);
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
                  offset: Offset(0, AppSpacing.xs * (1 - t)),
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
