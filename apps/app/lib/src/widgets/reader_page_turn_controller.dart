import 'dart:async';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:material_ui/material_ui.dart';
import 'package:yomu/src/widgets/page_curl.dart';
import 'package:yomu/src/widgets/reader_curl_face_fade.dart';
import 'package:yomu/src/widgets/reader_spread_frame.dart';
import 'package:yomu_reader/yomu_reader.dart';

/// 一次翻页所处的阶段。
enum PageTurnPhase { idle, dragging, settling }

/// 阅读器翻页动画与卷页位图状态机（独立 `ChangeNotifier`，零 BuildContext / WidgetRef 依赖）。
final class ReaderPageTurnController extends ChangeNotifier {
  ReaderPageTurnController({
    required TickerProvider vsync,
    required Duration initialDuration,
    required this.onCommitTurn,
    required this.lookupCachedPageBytes,
    required this.loadPageBytes,
    required this.onSheetsChanged,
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
    _sheets = CurlSheets(onImageReady: _onSheetDecoded);
  }

  final ValueChanged<int> onCommitTurn;
  final Uint8List? Function(int pageIndex) lookupCachedPageBytes;
  final Future<Uint8List?> Function(String bookId, int pageIndex) loadPageBytes;
  final VoidCallback onSheetsChanged;

  late final AnimationController _turnController;
  late final ReaderCurlFaceFade _faceFade;
  late final CurlSheets _sheets;

  bool _disposed = false;
  bool _sheetsScheduled = false;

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
  CurlSheets get sheets => _sheets;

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
    _phase = PageTurnPhase.idle;
    _progress = 0;
    _commit = false;
    _plan = null;
    _faceFade.stop();
    notifyListeners();
    onSheetsChanged();
  }

  void clearSheets() => _sheets.clear();

  /// 并发预解码当前屏、前后相邻屏及进行中翻页涉及的位图。
  void scheduleSheets({
    required String bookId,
    required PageTurnEffect effect,
    required Set<int> Function() collectPages,
    required bool Function() isWanted,
  }) {
    if (effect != PageTurnEffect.curl) return;
    if (_sheetsScheduled) return;
    _sheetsScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _sheetsScheduled = false;
      if (_disposed || !isWanted()) return;
      final pinned = _plan?.pages ?? const <int>{};
      final pages = <int>{...collectPages(), ...pinned};
      unawaited(
        _sheets.ensure(
          pages: pages,
          pinned: pinned,
          decode: (int pageIndex) => _decodePage(
            bookId: bookId,
            pageIndex: pageIndex,
            isStillCurrent: isWanted,
          ),
          stillWanted: () => !_disposed && isWanted(),
        ),
      );
    });
  }

  int _dragSign(bool rightToLeft) {
    final forwardSign = rightToLeft ? 1 : -1;
    return _forward ? forwardSign : -forwardSign;
  }

  void _begin({required bool forward, required CurlPlan? plan}) {
    _forward = forward;
    _progress = 0;
    if (plan != null) {
      // 起手瞬间同步把已在 `ImageCache`（屏幕已显示或已预热）的页图借入 `_sheets`。
      for (final page in plan.pages) {
        _imageOrAdoptSync(page);
      }
    }
    final ready =
        plan != null &&
        PageCurlProgram.program != null &&
        plan.requiredPages.every((int p) => _sheets.imageFor(p) != null);
    _plan = ready ? plan : null;
    _finger = _plan?.motion.fingerAt(0) ?? (x: 0, y: 0);

    final active = _plan;
    if (active != null) {
      final sheetReady = _sheets.imageFor(active.sheetPage) != null;
      final backPage = active.backPage;
      final backReady = backPage == null || _sheets.imageFor(backPage) != null;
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

  void _onSheetDecoded(int page) {
    if (_disposed || _phase == PageTurnPhase.idle) return;
    final plan = _plan;
    if (plan == null || !plan.pages.contains(page)) return;
    _checkLateFaces(plan);
    notifyListeners();
  }

  void _checkLateFaces(CurlPlan plan) {
    _faceFade.checkLate(
      hasSheetImage: () => _imageOrAdoptSync(plan.sheetPage) != null,
      hasBackPage: plan.backPage != null,
      hasBackImage: () =>
          plan.backPage != null && _imageOrAdoptSync(plan.backPage!) != null,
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

  ui.Image? _imageOrAdoptSync(int pageIndex) {
    final existing = _sheets.imageFor(pageIndex);
    if (existing != null) return existing;
    final bytes = lookupCachedPageBytes(pageIndex);
    if (bytes == null) return null;
    final adopted = trySyncImageFromCache(bytes);
    if (adopted != null) _sheets.putSync(pageIndex, adopted);
    return _sheets.imageFor(pageIndex);
  }

  Future<ui.Image?> _decodePage({
    required String bookId,
    required int pageIndex,
    required bool Function() isStillCurrent,
  }) async {
    final cached = lookupCachedPageBytes(pageIndex);
    final Uint8List resolvedBytes;
    if (cached != null) {
      final sync = trySyncImageFromCache(cached);
      if (sync != null) return sync;
      resolvedBytes = cached;
    } else {
      final loaded = await loadPageBytes(bookId, pageIndex);
      if (loaded == null) return null;
      resolvedBytes = loaded;
    }
    if (_disposed || !isStillCurrent()) return null;
    return decodeThroughImageCache(
      resolvedBytes,
      onRegisterCancel: (VoidCallback cancel) =>
          _sheets.registerCancel(pageIndex, cancel),
    );
  }

  @override
  void dispose() {
    _disposed = true;
    _faceFade.dispose();
    _turnController.dispose();
    _sheets.dispose();
    super.dispose();
  }
}
