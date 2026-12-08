import 'dart:async';
import 'dart:typed_data';

import 'package:material_ui/material_ui.dart';
import 'package:yomu/src/widgets/page_curl.dart';
import 'package:yomu/src/widgets/reader_curl_face_fade.dart';
import 'package:yomu/src/widgets/reader_curl_sheet_loader.dart';
import 'package:yomu/src/widgets/reader_spread_frame.dart';
import 'package:yomu_reader/yomu_reader.dart';

/// 一次翻页所处的阶段。
enum PageTurnPhase { idle, dragging, settling }

/// 供视图层渲染的不可变翻页单帧快照（只读，与 [ReaderPageTurnController] 的可变状态解耦）。
final class PageTurnFrameState {
  const PageTurnFrameState({
    required this.isTurning,
    required this.forward,
    required this.progress,
    required this.plan,
    required this.finger,
    required this.sheetMix,
    required this.backMix,
    required this.sheets,
  });

  final bool isTurning;
  final bool forward;
  final double progress;
  final CurlPlan? plan;
  final ({double x, double y}) finger;
  final double sheetMix;
  final double backMix;
  final CurlSheets sheets;
}

/// 阅读器翻页动画与交互状态机（独立 `ChangeNotifier`，组合 [ReaderCurlSheetLoader] 与 [ReaderCurlFaceFade]）。
final class ReaderPageTurnController extends ChangeNotifier {
  ReaderPageTurnController({
    required TickerProvider vsync,
    required Duration initialDuration,
    required this.onCommitTurn,
    required Uint8List? Function(int physicalIndex) lookupCachedPageBytes,
    required Future<Uint8List?> Function(String bookId, int physicalIndex)
    loadPageBytes,
    required this.onSheetsChanged,
    this.onTurnIdle,
  }) {
    _turnController = AnimationController(
      vsync: vsync,
      duration: initialDuration,
    )..addListener(_onTurnTick);
    _turnController.addStatusListener(_onTurnStatus);
    _faceFade = ReaderCurlFaceFade(
      vsync: vsync,
      onTick: () {
        if (!_disposed && _phase != PageTurnPhase.idle) notifyListeners();
      },
    );
    _sheetLoader = ReaderCurlSheetLoader(
      lookupCachedPageBytes: lookupCachedPageBytes,
      loadPageBytes: loadPageBytes,
      onImageReady: _onSheetDecoded,
    );
  }

  final ValueChanged<int> onCommitTurn;
  final VoidCallback onSheetsChanged;
  final VoidCallback? onTurnIdle;

  late final AnimationController _turnController;
  late final ReaderCurlFaceFade _faceFade;
  late final ReaderCurlSheetLoader _sheetLoader;

  bool _disposed = false;
  PageTurnPhase _phase = PageTurnPhase.idle;
  bool _forward = true;
  bool _commit = false;
  double _progress = 0;
  CurlPlan? _plan;
  ({double x, double y}) _finger = (x: 0, y: 0);
  ({double x, double y}) _settleFrom = (x: 0, y: 0);
  double _settleFromProgress = 0;
  double _settleTarget = 0;
  Curve _settleCurve = Curves.easeOutCubic;

  PageTurnPhase get phase => _phase;
  bool get isIdle => _phase == PageTurnPhase.idle;
  bool get isTurning => _phase != PageTurnPhase.idle;
  bool get forward => _forward;
  double get progress => _progress;
  CurlPlan? get plan => _plan;
  bool get isCurling => _plan != null;
  bool get isHinged => _plan?.motion.hinged ?? false;
  ({double x, double y}) get finger => _finger;
  double get sheetMix => _faceFade.sheetMix;
  double get backMix => _faceFade.backMix;
  CurlSheets get sheets => _sheetLoader.sheets;

  /// 当前帧只读视图快照，供无状态渲染层消费。
  PageTurnFrameState get frameState => PageTurnFrameState(
    isTurning: isTurning,
    forward: _forward,
    progress: _progress,
    plan: _plan,
    finger: _finger,
    sheetMix: _faceFade.sheetMix,
    backMix: _faceFade.backMix,
    sheets: _sheetLoader.sheets,
  );

  bool canAnimate({
    required PageTurnStyle style,
    required double zoom,
    required SizeD viewport,
  }) =>
      style.animates &&
      _phase == PageTurnPhase.idle &&
      zoom <= 1.0 &&
      viewport.width > 0;

  /// 由外部（底栏箭头 / 音量键 / 点击）触发的翻页：和拖动走同一套动画。
  void turn(
    int delta, {
    required bool hasNeighbour,
    required PageTurnStyle style,
    required double zoom,
    required bool lockZoom,
    required SizeD viewport,
    required CurlPlan? Function(bool forward) planBuilder,
  }) {
    if (_phase != PageTurnPhase.idle) return;
    if (zoom > 1.0 && !lockZoom) return;
    if (!hasNeighbour ||
        !canAnimate(style: style, zoom: zoom, viewport: viewport)) {
      onCommitTurn(delta);
      return;
    }
    _begin(forward: delta > 0, plan: planBuilder(delta > 0));
    _commit = true;
    _phase = PageTurnPhase.settling;
    notifyListeners();
    _startSettle(1, style.duration, Curves.easeInOutCubic);
  }

  /// 横向拖动超过阈值后启动跟手翻页；返回是否成功进入拖动状态。
  bool startDrag({
    required double dx,
    required Offset origin,
    required Offset position,
    required SizeD viewport,
    required bool rightToLeft,
    required bool Function(bool forward) hasNeighbour,
    required CurlPlan? Function(bool forward) planBuilder,
  }) {
    final forwardSign = rightToLeft ? 1 : -1;
    final forward = dx * forwardSign > 0;
    if (!hasNeighbour(forward)) return false;
    _begin(forward: forward, plan: planBuilder(forward));
    _phase = PageTurnPhase.dragging;
    updateDrag(
      origin: origin,
      position: position,
      viewport: viewport,
      rightToLeft: rightToLeft,
    );
    return true;
  }

  void updateDrag({
    required Offset origin,
    required Offset position,
    required SizeD viewport,
    required bool rightToLeft,
  }) {
    final dragSign = _dragSign(rightToLeft);
    final along = (position.dx - origin.dx) * dragSign;
    final width = viewport.width <= 0 ? 1.0 : viewport.width;
    final plan = _plan;
    if (plan != null) _checkLateFaces(plan);
    _progress = (along / width).clamp(0.0, 1.0);
    final motion = plan?.motion;
    if (motion != null) {
      _finger = motion.dragFinger(along: along, dy: position.dy - origin.dy);
    }
    notifyListeners();
  }

  void endDrag({
    required double velocityX,
    required Duration baseDuration,
    required bool rightToLeft,
  }) {
    final decision = settlePageTurn(
      progress: _progress,
      velocityX: velocityX,
      base: baseDuration,
      forwardSign: _dragSign(rightToLeft),
    );
    _commit = decision.commit;
    _phase = PageTurnPhase.settling;
    _startSettle(
      decision.commit ? 1 : 0,
      decision.duration,
      Curves.easeOutCubic,
    );
  }

  void cancelDrag() {
    _turnController.stop();
    _phase = PageTurnPhase.idle;
    _progress = 0;
    _commit = false;
    _plan = null;
    _faceFade.stop();
    notifyListeners();
    onSheetsChanged();
    onTurnIdle?.call();
  }

  void clearSheets() => _sheetLoader.clear();

  void protectSheets(Set<int> physicalPages) =>
      _sheetLoader.protect(physicalPages);

  /// 并发预解码当前屏、前后相邻屏及进行中翻页涉及的物理页位图。
  void scheduleSheets({
    required String bookId,
    required PageTurnEffect effect,
    required Set<int> Function() collectPages,
    required bool Function() isWanted,
  }) => _sheetLoader.schedule(
    bookId: bookId,
    effect: effect,
    collectPages: collectPages,
    pinnedPages: () => _plan?.physicalPages ?? const <int>{},
    isWanted: isWanted,
  );

  int _dragSign(bool rightToLeft) {
    final forwardSign = rightToLeft ? 1 : -1;
    return _forward ? forwardSign : -forwardSign;
  }

  void _begin({required bool forward, required CurlPlan? plan}) {
    _forward = forward;
    _progress = 0;
    if (plan != null) {
      for (final page in plan.physicalPages) {
        _sheetLoader.imageOrAdoptSync(page);
      }
    }
    final ready =
        plan != null &&
        PageCurlProgram.program != null &&
        plan.requiredPhysicalPages.every(
          (int p) => _sheetLoader.imageFor(p) != null,
        );
    _plan = ready ? plan : null;
    _finger = _plan?.motion.fingerAt(0) ?? (x: 0, y: 0);

    final active = _plan;
    if (active != null) {
      final sheetReady =
          _sheetLoader.imageFor(active.sheetPhysicalPage) != null;
      final backPage = active.backPhysicalPage;
      final backReady =
          backPage == null || _sheetLoader.imageFor(backPage) != null;
      _faceFade.begin(
        sheetReady: sheetReady,
        hasBack: backPage != null,
        backReady: backReady,
      );
      if (!sheetReady || !backReady) onSheetsChanged();
    } else {
      _faceFade.resetOpaque();
    }
  }

  void _onSheetDecoded(int physicalPage) {
    if (_disposed || _phase == PageTurnPhase.idle) return;
    final plan = _plan;
    if (plan == null || !plan.physicalPages.contains(physicalPage)) return;
    _checkLateFaces(plan);
    notifyListeners();
  }

  void _checkLateFaces(CurlPlan plan) {
    _faceFade.checkLate(
      hasSheetImage: () =>
          _sheetLoader.imageOrAdoptSync(plan.sheetPhysicalPage) != null,
      hasBackPage: plan.backPhysicalPage != null,
      hasBackImage: () =>
          plan.backPhysicalPage != null &&
          _sheetLoader.imageOrAdoptSync(plan.backPhysicalPage!) != null,
    );
  }

  void _onTurnTick() {
    if (_disposed || _phase != PageTurnPhase.settling) return;
    final plan = _plan;
    if (plan != null) _checkLateFaces(plan);
    final t = _settleCurve.transform(_turnController.value);
    _progress = _settleFromProgress + (_settleTarget - _settleFromProgress) * t;
    final motion = plan?.motion;
    if (motion != null) {
      _finger = motion.settleFinger(
        from: _settleFrom,
        fromTurn: motion.turnOf(_settleFrom),
        toTurn: _settleTarget,
        t: t,
      );
    }
    notifyListeners();
  }

  void _onTurnStatus(AnimationStatus status) {
    if (status != AnimationStatus.completed) return;
    if (_phase != PageTurnPhase.settling) return;
    final commit = _commit;
    final delta = _forward ? 1 : -1;
    _phase = PageTurnPhase.idle;
    _commit = false;
    _plan = null;
    _progress = 0;
    _faceFade.stop();
    _turnController.reset();
    notifyListeners();
    if (commit) onCommitTurn(delta);
    onSheetsChanged();
    onTurnIdle?.call();
  }

  void _startSettle(double target, Duration duration, Curve curve) {
    _settleFrom = _finger;
    _settleFromProgress = _progress;
    _settleTarget = target;
    _settleCurve = curve;
    _turnController
      ..duration = duration
      ..value = 0;
    unawaited(_turnController.forward());
  }

  @override
  void dispose() {
    _disposed = true;
    _faceFade.dispose();
    _turnController.dispose();
    _sheetLoader.dispose();
    super.dispose();
  }
}
