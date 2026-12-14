import 'package:material_ui/material_ui.dart';
import 'package:yomu/src/widgets/reader_page.dart'
    show kFallbackPageHeight, kFallbackPageWidth;
import 'package:yomu/src/widgets/reader_spread_frame.dart';
import 'package:yomu/src/widgets/reader_zoom_animator.dart';
import 'package:yomu_design_system/yomu_design_system.dart';
import 'package:yomu_reader/yomu_reader.dart';

/// 阅读器缩放、溢出平移、双击弹簧缩放与长按放大镜控制器（独立 `ChangeNotifier`，零 WidgetRef/State 耦合）。
final class ReaderZoomController extends ChangeNotifier {
  ReaderZoomController({required TickerProvider vsync}) {
    _animator = ReaderZoomAnimator(
      vsync: vsync,
      onProgress: _onZoomProgress,
      onSettled: _settleZoom,
    );
  }

  /// 放大镜的倍数（Panels 一类阅读器都在 2–3 之间）：双击与长按放大镜共用同一档。
  static const double magnifyFactor = 2.5;

  late final ReaderZoomAnimator _animator;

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

  // 长按放大镜：按住期间以按下点为基准放大并跟手平移，松手回到 _holdRestore。
  bool _holding = false;
  ({double zoom, Offset pan})? _holdRestore;
  double _holdZoom = 1;
  Offset _holdFocal = Offset.zero;
  Offset _holdOrigin = Offset.zero;

  // 正在跑的过渡（null 表示当前没有过渡在跑）。
  ({double zoom, Offset pan})? _zoomFrom;
  ({double zoom, Offset pan})? _zoomTarget;

  double get zoom => _zoom;
  Offset get pan => _pan;
  bool get isZoomed => _zoom > 1.0;
  bool get overflowX => _overflowX;
  bool get overflowY => _overflowY;

  /// 长按放大镜是否正按着（手势层据此把其余指针挡在缩放/翻页之外）。
  bool get isHolding => _holding;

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

  /// 换屏 / 换适配方式时复位缩放与平移（并停掉正在跑的过渡与放大镜）。
  void reset({bool notify = false}) {
    _animator.stop();
    _zoomFrom = null;
    _zoomTarget = null;
    _holding = false;
    _holdRestore = null;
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
    // 放大镜的还原过渡还没跑完就又被碰到：直接落回原尺寸（最多补完 150ms 过渡的尾段）。
    // 不这样做，图片会停在半路——放大状态下点击不翻页，用户会以为卡住了。
    if (_holdRestore != null) _settleZoom();
    // 其余过渡（双击弹簧）只停住、不清目标：手指刚按下还不知道是拖动、捏合还是长按，
    // 长按起手时要靠它回到"被打断的那段过渡的终点"（见 beginHold）。
    _animator.stop();
    _startZoom = _zoom;
    _startPan = _pan;
    _startFocal = localFocalPoint;
    final layout = _layoutAt(_zoom, _pan, viewport, fit, mode);
    _startScale = layout.scale;
    _startContent = Offset(layout.content.left, layout.content.top);
  }

  /// 未放大但内容溢出视口（cover / fitWidth）时的单指平移。
  void applyPan(Offset localFocalPoint) {
    _endTransition();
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
    _endTransition();
    final nextZoom = (_startZoom * scale).clamp(1.0, 4.0);
    if (nextZoom <= 1.0) {
      _zoom = nextZoom;
      _pan = Offset.zero;
      notifyListeners();
      return;
    }
    final origin = zoomAboutFocal(
      contentLeft: _startContent.dx,
      contentTop: _startContent.dy,
      scale: _startScale,
      nextScale: _layoutAt(nextZoom, Offset.zero, viewport, fit, mode).scale,
      focalX: _startFocal.dx,
      focalY: _startFocal.dy,
      focalDeltaX: localFocalPoint.dx - _startFocal.dx,
      focalDeltaY: localFocalPoint.dy - _startFocal.dy,
    );
    _zoom = nextZoom;
    _pan = Offset(origin.left, origin.top);
    notifyListeners();
  }

  /// 双击：未放大时以点击点为中心放大到 [magnifyFactor]，已放大则还原。
  void toggleDoubleTapZoom({
    required Offset focal,
    required SizeD viewport,
    required FitMode fit,
    required ReadingMode mode,
    required AppMotion motion,
  }) {
    _holdRestore = null;
    if (_zoom > 1.0) {
      _animateZoomTo(zoom: 1, pan: Offset.zero, motion: motion);
      return;
    }
    final origin = zoomAboutFocal(
      contentLeft: _contentLeft,
      contentTop: _contentTop,
      scale: _currentScale,
      nextScale: _layoutAt(
        magnifyFactor,
        Offset.zero,
        viewport,
        fit,
        mode,
      ).scale,
      focalX: focal.dx,
      focalY: focal.dy,
    );
    _animateZoomTo(
      zoom: magnifyFactor,
      pan: Offset(origin.left, origin.top),
      motion: motion,
    );
  }

  /// 长按放大镜起手：把按下点送到视口中心并放大到 [magnifyFactor]
  /// （按住之前已经放得更大就保持原倍数，只把按下点送到中心）。
  void beginHold({
    required Offset focal,
    required SizeD viewport,
    required FitMode fit,
    required ReadingMode mode,
    required AppMotion motion,
  }) {
    _animator.stop();
    _holding = true;
    // 松手要回到"按住之前"的尺寸：上一段过渡（双击弹簧 / 上一次松手的还原）还没跑完
    // 就又按住时，回到那段过渡的终点，而不是半路的状态。
    final restore = _holdRestore ??= _zoomTarget ?? (zoom: _zoom, pan: _pan);
    _holdFocal = focal;
    _holdZoom = restore.zoom > magnifyFactor ? restore.zoom : magnifyFactor;
    final origin = zoomFocalToCenter(
      contentLeft: _contentLeft,
      contentTop: _contentTop,
      scale: _currentScale,
      nextScale: _layoutAt(_holdZoom, Offset.zero, viewport, fit, mode).scale,
      focalX: focal.dx,
      focalY: focal.dy,
      viewport: viewport,
    );
    _holdOrigin = _clampedOrigin(
      _holdZoom,
      Offset(origin.left, origin.top),
      viewport,
      fit,
      mode,
    );
    _animateZoomTo(
      zoom: _holdZoom,
      pan: _holdOrigin,
      motion: motion,
      quick: true,
    );
  }

  /// 按住期间拖动：内容 1:1 跟手；放大动画还没跑完时只挪目标，动画自己追过去。
  void updateHold(
    Offset localPosition, {
    required SizeD viewport,
    required FitMode fit,
    required ReadingMode mode,
  }) {
    if (!_holding) return;
    final dragged = _clampedOrigin(
      _holdZoom,
      _holdOrigin + (localPosition - _holdFocal),
      viewport,
      fit,
      mode,
    );
    // 被边缘夹住时把基准挪到夹紧后的位置：往回拖立刻跟手，
    // 不留"先把拖过头的距离退完才有反应"的死区。
    _holdOrigin = dragged;
    _holdFocal = localPosition;
    if (_animator.isAnimating) {
      _zoomTarget = (zoom: _holdZoom, pan: dragged);
      return;
    }
    _pan = dragged;
    notifyListeners();
  }

  /// 松手（或长按被系统取消）：用同样短的过渡回到按住之前的尺寸与位置。
  void endHold({required AppMotion motion}) {
    if (!_holding) return;
    _holding = false;
    final restore = _holdRestore ?? (zoom: _zoom, pan: _pan);
    _animateZoomTo(
      zoom: restore.zoom,
      pan: restore.pan,
      motion: motion,
      quick: true,
    );
  }

  /// [zoom] / [pan] 下的布局（内容尺寸与左上角已按"不露白边"夹紧）。
  PagedLayout _layoutAt(
    double zoom,
    Offset pan,
    SizeD viewport,
    FitMode fit,
    ReadingMode mode,
  ) => computePagedLayout(
    pageWidth: _pageWidth,
    pageHeight: _pageHeight,
    viewport: viewport,
    fit: fit,
    mode: mode,
    zoomFactor: zoom,
    panX: pan.dx,
    panY: pan.dy,
  );

  /// 引擎布局本来就会把平移夹进"不露白边"的范围；这里只是让放大镜的状态也用夹紧后的值，
  /// 免得"拖过头、再拖回来才有反应"（死区）。
  Offset _clampedOrigin(
    double zoom,
    Offset pan,
    SizeD viewport,
    FitMode fit,
    ReadingMode mode,
  ) {
    final content = _layoutAt(zoom, pan, viewport, fit, mode).content;
    return Offset(content.left, content.top);
  }

  /// 手势真的开始改缩放/平移了：之前被打断的过渡与"松手要回到的尺寸"不再作数。
  void _endTransition() {
    _zoomFrom = null;
    _zoomTarget = null;
    _holdRestore = null;
  }

  /// [quick] 用定时长缓出（长按放大镜要"快、短暂"），否则用弹簧（双击）。
  void _animateZoomTo({
    required double zoom,
    required Offset pan,
    required AppMotion motion,
    bool quick = false,
  }) {
    _zoomFrom = (zoom: _zoom, pan: _pan);
    _zoomTarget = (zoom: zoom, pan: pan);
    if (!motion.enabled) {
      _settleZoom();
      return;
    }
    _animator.run(motion: motion, quick: quick);
  }

  void _onZoomProgress(double t) {
    final from = _zoomFrom;
    final to = _zoomTarget;
    if (from == null || to == null) return;
    _zoom = from.zoom + (to.zoom - from.zoom) * t;
    _pan = Offset.lerp(from.pan, to.pan, t) ?? to.pan;
    notifyListeners();
  }

  /// 过渡收敛后**精确落位**：回到 1 时必须真的是 1，否则 `_zoom <= 1` 判定失效会卡死翻页。
  void _settleZoom() {
    final to = _zoomTarget;
    _zoomFrom = null;
    _zoomTarget = null;
    // 按住期间到达的是"放大"终点；松手后的还原到位才算回到原来尺寸。
    if (!_holding) _holdRestore = null;
    if (to == null) return;
    _zoom = to.zoom;
    _pan = to.pan;
    notifyListeners();
  }

  @override
  void dispose() {
    _animator.dispose();
    super.dispose();
  }
}
