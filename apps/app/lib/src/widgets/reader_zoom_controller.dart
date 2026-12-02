import 'dart:async';

import 'package:flutter/physics.dart' show SpringSimulation;
import 'package:material_ui/material_ui.dart';
import 'package:yomu/src/widgets/reader_page.dart'
    show kFallbackPageHeight, kFallbackPageWidth;
import 'package:yomu/src/widgets/reader_spread_frame.dart';
import 'package:yomu_design_system/yomu_design_system.dart';
import 'package:yomu_reader/yomu_reader.dart';

/// 阅读器缩放、溢出平移与双击弹簧缩放控制器（独立 `ChangeNotifier`，零 WidgetRef/State 耦合）。
final class ReaderZoomController extends ChangeNotifier {
  ReaderZoomController({required TickerProvider vsync}) {
    _zoomAnimation = AnimationController.unbounded(vsync: vsync, value: 1)
      ..addListener(_onZoomTick)
      ..addStatusListener(_onZoomStatus);
  }

  /// 双击放大的倍数（Panels 一类阅读器都在 2–3 之间）。
  static const double doubleTapZoomFactor = 2.5;

  /// 弹簧积分的收敛容差：太大最后会"顿"一下，太小又要多跑几十帧。
  static const Tolerance _zoomTolerance = Tolerance(
    distance: 0.002,
    velocity: 0.02,
  );

  late final AnimationController _zoomAnimation;

  double _zoom = 1;
  Offset _pan = Offset.zero;

  // 最近一帧的布局缓存：手势回调拿不到 LayoutBuilder 的 constraints，由 build 同步喂入。
  int _pageWidth = kFallbackPageWidth;
  int _pageHeight = kFallbackPageHeight;
  double _currentScale = 1;
  double _contentLeft = 0;
  double _contentTop = 0;
  bool _overflowX = false;
  bool _overflowY = false;
  double _panMinX = 0;
  double _panMinY = 0;

  // 本次缩放/平移手势起手快照。
  Offset _startFocal = Offset.zero;
  Offset _startPan = Offset.zero;
  double _startZoom = 1;
  double _startScale = 1;
  Offset _startContent = Offset.zero;

  ({double zoom, Offset pan})? _zoomFrom;
  ({double zoom, Offset pan})? _zoomTarget;

  double get zoom => _zoom;
  Offset get pan => _pan;
  bool get isZoomed => _zoom > 1.0;
  bool get overflowX => _overflowX;
  bool get overflowY => _overflowY;

  /// 由布局层在每次 build 计算完当前屏 [SpreadFrame] 后同步夹紧边界与当前缩放基准。
  void syncLayout(SpreadFrame frame, SizeD viewport) {
    _pageWidth = frame.totalWidth > 0 ? frame.totalWidth : kFallbackPageWidth;
    _pageHeight = frame.maxHeight > 0 ? frame.maxHeight : kFallbackPageHeight;
    _currentScale = frame.layout.scale;
    _contentLeft = frame.content.left;
    _contentTop = frame.content.top;
    _overflowX = frame.content.width > viewport.width + 0.5;
    _overflowY = frame.content.height > viewport.height + 0.5;
    _panMinX = _overflowX ? viewport.width - frame.content.width : 0;
    _panMinY = _overflowY ? viewport.height - frame.content.height : 0;
  }

  /// 换屏 / 换适配方式时复位缩放与平移（并停掉正在跑的弹簧）。
  void reset({bool notify = false}) {
    _zoomAnimation.stop();
    _zoomFrom = null;
    _zoomTarget = null;
    _zoom = 1;
    _pan = Offset.zero;
    if (notify) notifyListeners();
  }

  /// 锁定缩放翻页时仅把平移回中，避免上一页的平移区间越界。
  void resetPanOnly() {
    if (_pan == Offset.zero) return;
    _pan = Offset.zero;
    notifyListeners();
  }

  /// 记下一次缩放/平移手势的起手焦点、初始比例与内容左上角。
  void beginGesture({
    required Offset localFocalPoint,
    required SizeD viewport,
    required FitMode fit,
    required ReadingMode mode,
  }) {
    _zoomAnimation.stop();
    _startZoom = _zoom;
    _startPan = _pan;
    _startFocal = localFocalPoint;
    final layout = computePagedLayout(
      pageWidth: _pageWidth,
      pageHeight: _pageHeight,
      viewport: viewport,
      fit: fit,
      mode: mode,
      zoomFactor: _zoom,
      panX: _pan.dx,
      panY: _pan.dy,
    );
    _startScale = layout.scale;
    _startContent = Offset(layout.content.left, layout.content.top);
  }

  /// 未放大但内容溢出视口（cover / fitWidth）时的单指平移。
  void applyPan(Offset localFocalPoint) {
    final dx = _startPan.dx + (localFocalPoint.dx - _startFocal.dx);
    final dy = _startPan.dy + (localFocalPoint.dy - _startFocal.dy);
    _pan = Offset(
      _overflowX ? dx.clamp(_panMinX, 0.0).toDouble() : 0,
      _overflowY ? dy.clamp(_panMinY, 0.0).toDouble() : 0,
    );
    notifyListeners();
  }

  /// 双指缩放或放大态单指拖动：以两指中点为基准反推新的内容左上角。
  void applyZoom({
    required Offset localFocalPoint,
    required double scale,
    required SizeD viewport,
    required FitMode fit,
    required ReadingMode mode,
  }) {
    final nextZoom = (_startZoom * scale).clamp(1.0, 4.0);
    if (nextZoom <= 1.0) {
      _zoom = nextZoom;
      _pan = Offset.zero;
      notifyListeners();
      return;
    }
    final nextScale = computePagedLayout(
      pageWidth: _pageWidth,
      pageHeight: _pageHeight,
      viewport: viewport,
      fit: fit,
      mode: mode,
      zoomFactor: nextZoom,
    ).scale;
    final origin = zoomAboutFocal(
      contentLeft: _startContent.dx,
      contentTop: _startContent.dy,
      scale: _startScale,
      nextScale: nextScale,
      focalX: _startFocal.dx,
      focalY: _startFocal.dy,
      focalDeltaX: localFocalPoint.dx - _startFocal.dx,
      focalDeltaY: localFocalPoint.dy - _startFocal.dy,
    );
    _zoom = nextZoom;
    _pan = Offset(origin.left, origin.top);
    notifyListeners();
  }

  /// 双击：未放大时以点击点为中心放大到 [doubleTapZoomFactor]，已放大则还原。
  void toggleDoubleTapZoom({
    required Offset focal,
    required SizeD viewport,
    required FitMode fit,
    required ReadingMode mode,
    required AppMotion motion,
  }) {
    if (_zoom > 1.0) {
      _animateZoomTo(zoom: 1, pan: Offset.zero, motion: motion);
      return;
    }
    final nextScale = computePagedLayout(
      pageWidth: _pageWidth,
      pageHeight: _pageHeight,
      viewport: viewport,
      fit: fit,
      mode: mode,
      zoomFactor: doubleTapZoomFactor,
    ).scale;
    final origin = zoomAboutFocal(
      contentLeft: _contentLeft,
      contentTop: _contentTop,
      scale: _currentScale,
      nextScale: nextScale,
      focalX: focal.dx,
      focalY: focal.dy,
    );
    _animateZoomTo(
      zoom: doubleTapZoomFactor,
      pan: Offset(origin.left, origin.top),
      motion: motion,
    );
  }

  void _animateZoomTo({
    required double zoom,
    required Offset pan,
    required AppMotion motion,
  }) {
    if (!motion.enabled) {
      _zoom = zoom;
      _pan = pan;
      notifyListeners();
      return;
    }
    _zoomFrom = (zoom: _zoom, pan: _pan);
    _zoomTarget = (zoom: zoom, pan: pan);
    _zoomAnimation
      ..stop()
      ..value = 0;
    unawaited(
      _zoomAnimation.animateWith(
        SpringSimulation(motion.gentle, 0, 1, 0, tolerance: _zoomTolerance),
      ),
    );
  }

  void _onZoomTick() {
    final from = _zoomFrom;
    final to = _zoomTarget;
    if (from == null || to == null) return;
    final t = _zoomAnimation.value.clamp(0.0, 1.0);
    _zoom = from.zoom + (to.zoom - from.zoom) * t;
    _pan = Offset.lerp(from.pan, to.pan, t) ?? to.pan;
    notifyListeners();
  }

  /// 弹簧收敛后**精确落位**：回到 1 时必须真的是 1，否则 `_zoom <= 1` 判定失效会卡死翻页。
  void _onZoomStatus(AnimationStatus status) {
    if (status != AnimationStatus.completed) return;
    final to = _zoomTarget;
    _zoomFrom = null;
    _zoomTarget = null;
    if (to == null) return;
    _zoom = to.zoom;
    _pan = to.pan;
    notifyListeners();
  }

  @override
  void dispose() {
    _zoomAnimation.dispose();
    super.dispose();
  }
}
