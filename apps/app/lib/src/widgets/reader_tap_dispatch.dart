import 'dart:async';

import 'package:flutter/gestures.dart' show kDoubleTapTimeout;
import 'package:material_ui/material_ui.dart';
import 'package:yomu_reader/yomu_reader.dart';

/// 阅读器指针单击区域与双击缩放判别器（独立黑盒协作者，可脱离 Widget 树单测）。
///
/// 点击判定用自己的指针记账：`onTapUp` 与 `onScaleStart/Update` 在同一个
/// gesture arena 里会互相抢，实测 tap 会被 scale 吃掉导致翻页无响应。
final class ReaderTapDispatcher {
  ReaderTapDispatcher({
    required this.isIdle,
    required this.onTurn,
    required this.onToggleChrome,
    required this.onDoubleTapZoom,
  });

  /// 指针移动超过这个距离就不算点击（拖拽/缩放）。
  static const double tapSlop = 12;

  final bool Function() isIdle;
  final ValueChanged<int> onTurn;
  final VoidCallback onToggleChrome;
  final ValueChanged<Offset> onDoubleTapZoom;

  int _activePointers = 0;
  Offset? _downAt;

  /// 中间区域的单击要等双击窗口过去才切 chrome：等不到第二下才算单击。
  Timer? _singleTapTimer;

  void onPointerDown(PointerDownEvent event) {
    _activePointers++;
    _downAt = _activePointers == 1 ? event.localPosition : null;
  }

  void onPointerUp(
    PointerUpEvent event, {
    required SizeD viewport,
    required TapZonePreset tapZone,
    required bool rightToLeft,
    required bool doubleTapZoom,
  }) {
    if (_activePointers > 0) _activePointers--;
    final down = _downAt;
    _downAt = null;
    if (down == null || _activePointers > 0) return;
    // 移动超过阈值视为拖拽/缩放，不当作点击。
    if ((event.localPosition - down).distance > tapSlop) return;
    dispatchTap(
      down,
      viewport: viewport,
      tapZone: tapZone,
      rightToLeft: rightToLeft,
      doubleTapZoom: doubleTapZoom,
    );
  }

  void onPointerCancel(PointerCancelEvent event) {
    _activePointers = 0;
    _downAt = null;
  }

  /// 这次按压已被别的交互接管（如长按放大镜）：松手不再当作点击，
  /// 否则长按结束会顺带翻一页或把 chrome 切掉。
  void suppressCurrentPress() => _downAt = null;

  /// 点击分派（RDR-07）：按用户选的点击区预设决定翻页/切 chrome。
  ///
  /// 翻页区**不等**双击窗口（为了双击把翻页拖慢 300ms 不可接受）；
  /// 中间区既要切 chrome、又要能双击缩放，所以单击必须等窗口过去——
  /// 除非用户关掉了双击缩放，那时中间区也立即生效。
  void dispatchTap(
    Offset position, {
    required SizeD viewport,
    required TapZonePreset tapZone,
    required bool rightToLeft,
    required bool doubleTapZoom,
  }) {
    if (!isIdle()) return;
    final zone = resolveTapZone(
      preset: tapZone,
      dx: position.dx,
      dy: position.dy,
      width: viewport.width,
      height: viewport.height,
      rightToLeft: rightToLeft,
    );
    if (zone == TapZoneAction.previous) {
      onTurn(-1);
      return;
    }
    if (zone == TapZoneAction.next) {
      onTurn(1);
      return;
    }
    if (!doubleTapZoom) {
      onToggleChrome();
      return;
    }
    final pending = _singleTapTimer;
    if (pending != null && pending.isActive) {
      pending.cancel();
      _singleTapTimer = null;
      onDoubleTapZoom(position);
      return;
    }
    _singleTapTimer = Timer(kDoubleTapTimeout, () {
      _singleTapTimer = null;
      onToggleChrome();
    });
  }

  void dispose() {
    _singleTapTimer?.cancel();
    _singleTapTimer = null;
  }
}
