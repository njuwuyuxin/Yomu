import 'dart:async';

import 'package:flutter/physics.dart' show SpringSimulation;
import 'package:material_ui/material_ui.dart';
import 'package:yomu_design_system/yomu_design_system.dart';

/// 缩放/平移过渡的时间驱动：只管"0→1 的进度"，不管 zoom/pan 本身（那是
/// `ReaderZoomController` 的事）。弹簧与定时长缓出共用一个 `AnimationController`。
final class ReaderZoomAnimator {
  ReaderZoomAnimator({
    required TickerProvider vsync,
    required this.onProgress,
    required this.onSettled,
  }) {
    _controller = AnimationController.unbounded(vsync: vsync, value: 1)
      ..addListener(_onTick)
      ..addStatusListener(_onStatus);
  }

  /// 弹簧积分的收敛容差：太大最后会"顿"一下，太小又要多跑几十帧。
  static const Tolerance _tolerance = Tolerance(
    distance: 0.002,
    velocity: 0.02,
  );

  /// 进度推进（0..1；弹簧可能略微过冲，由调用方夹紧）。
  final ValueChanged<double> onProgress;

  /// 过渡跑完：调用方据此精确落位到目标值。
  final VoidCallback onSettled;

  late final AnimationController _controller;

  bool get isAnimating => _controller.isAnimating;

  /// 从 0 重新跑到 1。[quick] 用定时长缓出（长按放大镜要"快、短暂"），否则跑弹簧（双击）。
  void run({required AppMotion motion, bool quick = false}) {
    _controller
      ..stop()
      ..value = 0;
    unawaited(
      quick
          ? _controller.animateTo(
              1,
              duration: motion.quick,
              curve: motion.standardCurve,
            )
          : _controller.animateWith(
              SpringSimulation(motion.gentle, 0, 1, 0, tolerance: _tolerance),
            ),
    );
  }

  void stop() => _controller.stop();

  void dispose() => _controller.dispose();

  void _onTick() => onProgress(_controller.value.clamp(0.0, 1.0));

  void _onStatus(AnimationStatus status) {
    if (status == AnimationStatus.completed) onSettled();
  }
}
