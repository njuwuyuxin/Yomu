import 'package:material_ui/material_ui.dart';
import 'package:yomu/src/widgets/page_curl.dart';
import 'package:yomu/src/widgets/reader_page_turn_controller.dart';
import 'package:yomu/src/widgets/reader_spread_frame.dart';
import 'package:yomu/src/widgets/reader_zoom_controller.dart';
import 'package:yomu_reader/yomu_reader.dart';

/// 阅读器单指/双指手势仲裁器：
/// 协调 [ReaderZoomController] 与 [ReaderPageTurnController] 的手势归属权：
/// - 双指始终走缩放（若正在跟手翻页则立即取消翻页）；
/// - 画面横向未溢出且满足水平拖拽阈值时进入跟手翻页；
/// - 已放大时单指拖动走缩放内平移，未放大但内容溢出视口时单指走溢出平移。
final class ReaderGestureArbiter {
  ReaderGestureArbiter({required this.zoom, required this.turn});

  /// 超过这个横向位移才开始跟手翻页（太小会误吃点击）。
  static const double dragStartSlop = 14;

  final ReaderZoomController zoom;
  final ReaderPageTurnController turn;

  bool _gestureZoom = false;
  bool _dragCandidate = false;
  Offset _dragOrigin = Offset.zero;

  void onScaleStart(
    ScaleStartDetails details, {
    required SizeD viewport,
    required FitMode fit,
    required ReadingMode mode,
    required PageTurnStyle style,
  }) {
    zoom.beginGesture(
      localFocalPoint: details.localFocalPoint,
      viewport: viewport,
      fit: fit,
      mode: mode,
    );
    _gestureZoom = details.pointerCount > 1;
    _dragOrigin = details.localFocalPoint;
    final canTurn = turn.canAnimate(
      style: style,
      zoom: zoom.zoom,
      viewport: viewport,
    );
    // 画面横向溢出时，横向拖动是在"平移看被裁掉的部分"，不能同时当翻页。
    _dragCandidate = canTurn && !zoom.overflowX;
  }

  void onScaleUpdate(
    ScaleUpdateDetails details, {
    required SizeD viewport,
    required FitMode fit,
    required ReadingMode mode,
    required bool rightToLeft,
    required bool Function(bool forward) hasNeighbour,
    required CurlPlan? Function(bool forward) planBuilder,
  }) {
    if (details.pointerCount > 1) {
      _gestureZoom = true;
      _dragCandidate = false;
      if (turn.phase == PageTurnPhase.dragging) {
        turn.cancelDrag();
      }
      zoom.applyZoom(
        localFocalPoint: details.localFocalPoint,
        scale: details.scale,
        viewport: viewport,
        fit: fit,
        mode: mode,
      );
      return;
    }
    if (turn.phase == PageTurnPhase.dragging) {
      turn.updateDrag(
        origin: _dragOrigin,
        position: details.localFocalPoint,
        viewport: viewport,
        rightToLeft: rightToLeft,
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
          viewport: viewport,
          rightToLeft: rightToLeft,
          hasNeighbour: hasNeighbour,
          planBuilder: planBuilder,
        );
        if (!started) _dragCandidate = false;
        return;
      }
      if (delta.dy.abs() > dragStartSlop) _dragCandidate = false;
    }
    if (zoom.isZoomed) {
      zoom.applyZoom(
        localFocalPoint: details.localFocalPoint,
        scale: details.scale,
        viewport: viewport,
        fit: fit,
        mode: mode,
      );
      return;
    }
    if (zoom.overflowX || zoom.overflowY) {
      zoom.applyPan(details.localFocalPoint);
    }
  }

  void onScaleEnd(
    ScaleEndDetails details, {
    required Duration baseDuration,
    required bool rightToLeft,
  }) {
    _dragCandidate = false;
    _gestureZoom = false;
    if (turn.phase != PageTurnPhase.dragging) return;
    turn.endDrag(
      velocityX: details.velocity.pixelsPerSecond.dx,
      baseDuration: baseDuration,
      rightToLeft: rightToLeft,
    );
  }
}
