import 'package:material_ui/material_ui.dart';
import 'package:yomu/src/widgets/page_curl.dart';
import 'package:yomu/src/widgets/reader_hold_tracker.dart';
import 'package:yomu/src/widgets/reader_page_turn_controller.dart';
import 'package:yomu/src/widgets/reader_spread_frame.dart';
import 'package:yomu/src/widgets/reader_tap_dispatch.dart';
import 'package:yomu/src/widgets/reader_zoom_controller.dart';
import 'package:yomu_design_system/yomu_design_system.dart';
import 'package:yomu_reader/yomu_reader.dart';

/// 阅读器手势仲裁器：跨页上所有输入（原始指针的点击区 / 双击 / 长按，以及 scale 的
/// 缩放 / 跟手翻页）的唯一入口，视图层只把回调原样接到 `Listener` / `GestureDetector` 上。
///
/// 协调 [ReaderZoomController] 与 [ReaderPageTurnController] 的手势归属权：
/// - 双指始终走缩放（若正在跟手翻页则立即取消翻页）；
/// - 画面横向未溢出且满足水平拖拽阈值时进入跟手翻页；
/// - 已放大时单指拖动走缩放内平移，未放大但内容溢出视口时单指走溢出平移；
/// - 长按放大镜按住期间，按下的那根指针归放大镜（拖动跟手、松手复原），
///   scale 那边整段手势忽略——长按是原始指针记账，scale 仍会收到这些移动。
///
/// 手势回调拿不到 `LayoutBuilder` 的 constraints 与 widget 字段，由视图在每次 build 用
/// [configure] 同步喂入（与 `ReaderZoomController.syncLayout` 同一套约定）。
final class ReaderGestureArbiter {
  ReaderGestureArbiter({
    required this.zoom,
    required this.turn,
    required ValueChanged<int> onTurn,
    required VoidCallback onToggleChrome,
  }) {
    _taps = ReaderTapDispatcher(
      isIdle: () => turn.isIdle,
      onTurn: onTurn,
      onToggleChrome: onToggleChrome,
      onDoubleTapZoom: onDoubleTap,
    );
    _hold = ReaderHoldTracker(
      onStart: onHoldStart,
      onMove: onHoldMove,
      onEnd: onHoldEnd,
    );
  }

  /// 超过这个横向位移才开始跟手翻页（太小会误吃点击）。
  static const double dragStartSlop = 14;

  final ReaderZoomController zoom;
  final ReaderPageTurnController turn;

  late final ReaderTapDispatcher _taps;
  late final ReaderHoldTracker _hold;

  late SizeD _viewport;
  late FitMode _fit;
  late ReadingMode _mode;
  late PageTurnStyle _style;
  late bool _rightToLeft;
  late AppMotion _motion;
  late TapZonePreset _tapZone;
  late bool _doubleTapZoom;
  late bool Function(bool forward) _hasNeighbour;
  late CurlPlan? Function(bool forward) _planBuilder;

  bool _gestureZoom = false;
  bool _dragCandidate = false;
  bool _blocked = false;
  Offset _dragOrigin = Offset.zero;

  void configure({
    required SizeD viewport,
    required FitMode fit,
    required ReadingMode mode,
    required PageTurnStyle style,
    required bool rightToLeft,
    required AppMotion motion,
    required TapZonePreset tapZone,
    required bool doubleTapZoom,
    required bool Function(bool forward) hasNeighbour,
    required CurlPlan? Function(bool forward) planBuilder,
  }) {
    _viewport = viewport;
    _fit = fit;
    _mode = mode;
    _style = style;
    _rightToLeft = rightToLeft;
    _motion = motion;
    _tapZone = tapZone;
    _doubleTapZoom = doubleTapZoom;
    _hasNeighbour = hasNeighbour;
    _planBuilder = planBuilder;
  }

  void dispose() {
    _hold.dispose();
    _taps.dispose();
  }

  // ---- 原始指针：点击区 / 双击 / 长按 ----

  void onPointerDown(PointerDownEvent event) {
    _taps.onPointerDown(event);
    _hold.pointerDown(event);
  }

  void onPointerMove(PointerMoveEvent event) => _hold.pointerMove(event);

  void onPointerUp(PointerUpEvent event) {
    _hold.pointerUp(event);
    _taps.onPointerUp(
      event,
      viewport: _viewport,
      tapZone: _tapZone,
      rightToLeft: _rightToLeft,
      doubleTapZoom: _doubleTapZoom,
    );
  }

  void onPointerCancel(PointerCancelEvent event) {
    _hold.pointerCancel(event);
    _taps.onPointerCancel(event);
  }

  void onDoubleTap(Offset focal) => zoom.toggleDoubleTapZoom(
    focal: focal,
    viewport: _viewport,
    fit: _fit,
    mode: _mode,
    motion: _motion,
  );

  /// 长按放大镜起手：按下点送到视口中心放大；这一下不再算点击。
  void onHoldStart(Offset position) {
    // 松手若还当作点击，长按结束会顺带翻一页或把 chrome 切掉。
    _taps.suppressCurrentPress();
    zoom.beginHold(
      focal: position,
      viewport: _viewport,
      fit: _fit,
      mode: _mode,
      motion: _motion,
    );
  }

  /// 按住期间拖动：内容跟手。
  void onHoldMove(Offset position) =>
      zoom.updateHold(position, viewport: _viewport, fit: _fit, mode: _mode);

  /// 松手或长按被系统取消（来电、通知栏下拉等）：回到按住之前的尺寸。
  void onHoldEnd() => zoom.endHold(motion: _motion);

  // ---- scale：缩放 / 跟手翻页 ----

  void onScaleStart(ScaleStartDetails details) {
    // 放大镜按住期间才起手（或中途因抬手重启）的手势整段忽略，直到最后一根手指抬起；
    // 不能只挡起手——否则松手后它会拿上一段手势的起手快照去算，跳一下。
    // 起手在按住之前（长按是按下一段时间后才成立）的那一段由 onScaleUpdate 按 isHolding 挡。
    if (_blocked) return;
    if (zoom.isHolding) {
      _blocked = true;
      return;
    }
    zoom.beginGesture(
      localFocalPoint: details.localFocalPoint,
      viewport: _viewport,
      fit: _fit,
      mode: _mode,
    );
    _gestureZoom = details.pointerCount > 1;
    _dragOrigin = details.localFocalPoint;
    final canTurn = turn.canAnimate(
      style: _style,
      zoom: zoom.zoom,
      viewport: _viewport,
    );
    // 画面横向溢出时，横向拖动是在"平移看被裁掉的部分"，不能同时当翻页。
    _dragCandidate = canTurn && !zoom.overflowX;
  }

  void onScaleUpdate(ScaleUpdateDetails details) {
    // 放大镜按住期间的移动全部归放大镜（原始指针那条线已经处理过跟手平移）。
    if (_blocked || zoom.isHolding) return;
    if (details.pointerCount > 1) {
      _gestureZoom = true;
      _dragCandidate = false;
      if (turn.phase == PageTurnPhase.dragging) {
        turn.cancelDrag();
      }
      zoom.applyZoom(
        localFocalPoint: details.localFocalPoint,
        scale: details.scale,
        viewport: _viewport,
        fit: _fit,
        mode: _mode,
      );
      return;
    }
    if (turn.phase == PageTurnPhase.dragging) {
      turn.updateDrag(
        origin: _dragOrigin,
        position: details.localFocalPoint,
        viewport: _viewport,
        rightToLeft: _rightToLeft,
      );
      return;
    }
    if (_dragCandidate && !_gestureZoom) {
      final delta = details.localFocalPoint - _dragOrigin;
      if (delta.dx.abs() > dragStartSlop &&
          delta.dx.abs() > delta.dy.abs() * 1.4) {
        final started = turn.startDrag(
          dx: delta.dx,
          origin: _dragOrigin,
          position: details.localFocalPoint,
          viewport: _viewport,
          rightToLeft: _rightToLeft,
          hasNeighbour: _hasNeighbour,
          planBuilder: _planBuilder,
        );
        if (!started) _dragCandidate = false;
        // 已经进入跟手翻页：这一下不再可能变成长按。
        if (started) _hold.cancelPending();
        return;
      }
      if (delta.dy.abs() > dragStartSlop) _dragCandidate = false;
    }
    if (zoom.isZoomed) {
      zoom.applyZoom(
        localFocalPoint: details.localFocalPoint,
        scale: details.scale,
        viewport: _viewport,
        fit: _fit,
        mode: _mode,
      );
      return;
    }
    if (zoom.overflowX || zoom.overflowY) {
      zoom.applyPan(details.localFocalPoint);
    }
  }

  void onScaleEnd(ScaleEndDetails details) {
    if (_blocked) {
      // 多指时每抬起一根手指都会来一次 onEnd；全部抬起才算这段手势结束。
      if (details.pointerCount == 0) _blocked = false;
      return;
    }
    _dragCandidate = false;
    _gestureZoom = false;
    if (turn.phase != PageTurnPhase.dragging) return;
    turn.endDrag(
      velocityX: details.velocity.pixelsPerSecond.dx,
      baseDuration: _style.duration,
      rightToLeft: _rightToLeft,
    );
  }
}
