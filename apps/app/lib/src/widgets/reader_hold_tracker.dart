import 'dart:async';

import 'package:flutter/gestures.dart' show kLongPressTimeout, kTouchSlop;
import 'package:material_ui/material_ui.dart';

/// 长按放大镜的按压记账：只认原始指针，不进 gesture arena。
///
/// 为什么不用 `LongPressGestureRecognizer`：它和 `ScaleGestureRecognizer` 同处一个
/// arena 时，"一次移动就越过 slop"的那一下只会让 scale 拿到 `onStart`，对应的
/// `onUpdate` 要等下一次移动才来（arena 要等长按先表态才结算）——单次移动的拖拽就丢了。
/// 和"点击当初被 scale 吃掉"是同一类问题，所以这里自己记账：
/// 按下没动到 [kLongPressTimeout] 就算长按，之后的移动全部归放大镜。
final class ReaderHoldTracker {
  ReaderHoldTracker({
    required this.onStart,
    required this.onMove,
    required this.onEnd,
  });

  /// 按住到了阈值（位置是按下点，和系统长按一致）。
  final ValueChanged<Offset> onStart;

  /// 长按成立之后的移动（不限距离）。
  final ValueChanged<Offset> onMove;

  /// 长按成立之后松手或被系统取消。
  final VoidCallback onEnd;

  int? _pointer;
  Offset _downAt = Offset.zero;
  Timer? _timer;
  bool _holding = false;

  void pointerDown(PointerDownEvent event) {
    if (_pointer != null) {
      // 还没到阈值就来了第二根手指：这是在捏合缩放，不是长按。
      if (!_holding) _reset();
      return;
    }
    _pointer = event.pointer;
    _downAt = event.localPosition;
    _timer = Timer(kLongPressTimeout, _fire);
  }

  void pointerMove(PointerMoveEvent event) {
    if (event.pointer != _pointer) return;
    if (_holding) {
      onMove(event.localPosition);
      return;
    }
    if ((event.localPosition - _downAt).distance > kTouchSlop) _reset();
  }

  void pointerUp(PointerUpEvent event) {
    if (event.pointer == _pointer) _finish();
  }

  void pointerCancel(PointerCancelEvent event) {
    if (event.pointer == _pointer) _finish();
  }

  void dispose() {
    _timer?.cancel();
    _timer = null;
  }

  /// 起手阶段被别的交互接管（如已经开始跟手翻页）：取消还没到阈值的长按。
  void cancelPending() {
    if (!_holding) _reset();
  }

  void _fire() {
    _timer = null;
    if (_pointer == null) return;
    _holding = true;
    onStart(_downAt);
  }

  void _finish() {
    final wasHolding = _holding;
    _reset();
    if (wasHolding) onEnd();
  }

  void _reset() {
    _timer?.cancel();
    _timer = null;
    _pointer = null;
    _holding = false;
  }
}
