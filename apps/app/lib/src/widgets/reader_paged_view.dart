import 'dart:async';
import 'dart:typed_data';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:yomu/src/providers/active_source_provider.dart';
import 'package:yomu/src/providers/reader_providers.dart';
import 'package:yomu/src/widgets/page_curl.dart';
import 'package:yomu/src/widgets/reader_gesture_arbiter.dart';
import 'package:yomu/src/widgets/reader_page.dart';
import 'package:yomu/src/widgets/reader_page_metrics.dart';
import 'package:yomu/src/widgets/reader_page_turn_controller.dart';
import 'package:yomu/src/widgets/reader_palette.dart';
import 'package:yomu/src/widgets/reader_spread_frame.dart';
import 'package:yomu/src/widgets/reader_tap_dispatch.dart';
import 'package:yomu/src/widgets/reader_turn_layers.dart';
import 'package:yomu/src/widgets/reader_zoom_controller.dart';
import 'package:yomu/src/widgets/scoped_source_scope.dart';
import 'package:yomu_design_system/yomu_design_system.dart';
import 'package:yomu_domain/yomu_domain.dart';
import 'package:yomu_reader/yomu_reader.dart';

/// 单页 / 双页的绘制与交互协调层。
///
/// 通过组合以下独立协作者实现（零 `part`、零状态切块 `mixin`）：
/// - [SpreadFrame] / [CurlPlan]：纯几何跨页与卷页规划；
/// - [ReaderZoomController]：缩放、溢出平移与弹簧缩放动画；
/// - [ReaderPageTurnController]：跟手/自动翻页状态机与卷页位图预解码；
/// - [ReaderTapDispatcher]：指针点击区与双击窗口判定；
/// - [buildReaderTurningLayers]：无状态翻页图层拼装。
class ReaderPagedView extends ConsumerStatefulWidget {
  const ReaderPagedView({
    required this.bookId,
    required this.pages,
    required this.spread,
    required this.rightToLeft,
    required this.palette,
    required this.onTurn,
    required this.onToggleChrome,
    this.fit = FitMode.contain,
    this.doublePage = false,
    this.nextSpread,
    this.previousSpread,
    this.pageHalf = PageHalf.full,
    this.nextPageHalf = PageHalf.full,
    this.previousPageHalf = PageHalf.full,
    this.style = const PageTurnStyle(),
    this.lockZoom = false,
    this.trimBorders = false,
    this.tapZone = TapZonePreset.automatic,
    this.doubleTapZoom = true,
    super.key,
  });

  final String bookId;

  /// 全书页元数据（尺寸未知时按 [kFallbackPageWidth] × [kFallbackPageHeight] 处理）。
  final List<PageInfo> pages;

  /// 当前跨页包含的 **0 基**页索引，1–2 个。
  final List<int> spread;

  final bool rightToLeft;
  final ReaderPalette palette;

  /// 单页适配方式（UI-P1-3）。双页模式下一律按 `contain`，见引擎注释。
  final FitMode fit;

  /// 当前是不是双页模式：决定引擎是否忽略 [fit]（一跨页两页并排，铺满会裁掉另一页）。
  final bool doublePage;

  /// 翻页请求：-1 上一屏，+1 下一屏（由外部决定是"一页"还是"一跨页"）。
  final ValueChanged<int> onTurn;

  final VoidCallback onToggleChrome;

  /// 相邻的跨页：拖动时先画在下面，翻过去才真正换页。
  final List<int>? nextSpread;
  final List<int>? previousSpread;

  /// 宽页自动切分时当前/相邻帧的半幅裁切（LMB-01）。
  final PageHalf pageHalf;
  final PageHalf nextPageHalf;
  final PageHalf previousPageHalf;

  final PageTurnStyle style;

  /// 翻页后保持缩放比例（UI-P3-4）。
  final bool lockZoom;

  /// 点击区预设与双击缩放（RDR-07）。
  final TapZonePreset tapZone;
  final bool doubleTapZoom;

  /// 自动裁掉页图白边（UI-P3-10）。
  final bool trimBorders;

  @override
  ReaderPagedViewState createState() => ReaderPagedViewState();
}

class ReaderPagedViewState extends ConsumerState<ReaderPagedView>
    with TickerProviderStateMixin {
  late final ReaderZoomController _zoomController;
  late final ReaderPageTurnController _turnController;
  late final ReaderGestureArbiter _gestureArbiter;
  late final ReaderTapDispatcher _tapDispatcher;

  SizeD _viewport = const SizeD(0, 0);
  final Map<int, ({int width, int height})> _measuredSizes =
      <int, ({int width, int height})>{};
  final Map<int, BorderCrop> _pageCrops = <int, BorderCrop>{};

  ReadingMode get _engineMode =>
      widget.doublePage ? ReadingMode.doublePage : ReadingMode.paged;

  @override
  void initState() {
    super.initState();
    _zoomController = ReaderZoomController(vsync: this)
      ..addListener(_onControllerTick);
    _turnController = ReaderPageTurnController(
      vsync: this,
      initialDuration: widget.style.duration,
      onCommitTurn: (int delta) => widget.onTurn(delta),
      lookupCachedPageBytes: _lookupCachedPageBytes,
      loadPageBytes: _loadPageBytes,
      onSheetsChanged: _scheduleSheets,
    )..addListener(_onControllerTick);
    _gestureArbiter = ReaderGestureArbiter(
      zoom: _zoomController,
      turn: _turnController,
    );
    _tapDispatcher = ReaderTapDispatcher(
      isIdle: () => _turnController.isIdle,
      onTurn: turn,
      onToggleChrome: () {
        if (mounted) widget.onToggleChrome();
      },
      onDoubleTapZoom: _handleDoubleTapZoom,
    );
    unawaited(PageCurlProgram.ensureLoaded());
    _scheduleSheets();
  }

  @override
  void dispose() {
    _tapDispatcher.dispose();
    _turnController
      ..removeListener(_onControllerTick)
      ..dispose();
    _zoomController
      ..removeListener(_onControllerTick)
      ..dispose();
    super.dispose();
  }

  void _onControllerTick() {
    if (mounted) setState(() {});
  }

  /// 由外部（底栏箭头 / 音量键 / 点击）触发的翻页：和拖动走同一套动画。
  void turn(int delta) {
    final neighbour = delta > 0 ? widget.nextSpread : widget.previousSpread;
    _turnController.turn(
      delta,
      hasNeighbour: neighbour != null,
      style: widget.style,
      zoom: _zoomController.zoom,
      lockZoom: widget.lockZoom,
      viewport: _viewport,
      planBuilder: _planFor,
    );
  }

  @visibleForTesting
  double get debugProgress => _turnController.progress;

  /// 本次翻动是否在用卷页（否则是平移）。
  @visibleForTesting
  bool get debugCurling => _turnController.isCurling;

  /// 本次卷页是否铰接在书脊上（双页）。
  @visibleForTesting
  bool get debugHinged => _turnController.isHinged;

  @override
  void didUpdateWidget(ReaderPagedView oldWidget) {
    super.didUpdateWidget(oldWidget);
    final bookChanged = oldWidget.bookId != widget.bookId;
    final spreadChanged =
        !_sameSpread(oldWidget.spread, widget.spread) ||
        oldWidget.pageHalf != widget.pageHalf;
    final neighboursChanged =
        !_sameOptionalSpread(oldWidget.nextSpread, widget.nextSpread) ||
        !_sameOptionalSpread(oldWidget.previousSpread, widget.previousSpread) ||
        oldWidget.nextPageHalf != widget.nextPageHalf ||
        oldWidget.previousPageHalf != widget.previousPageHalf;
    final layoutChanged =
        oldWidget.fit != widget.fit ||
        oldWidget.doublePage != widget.doublePage;
    final effectChanged = oldWidget.style.effect != widget.style.effect;
    final directionChanged = oldWidget.rightToLeft != widget.rightToLeft;

    if (layoutChanged || bookChanged) {
      _zoomController.reset();
    } else if (spreadChanged) {
      if (widget.lockZoom) {
        _zoomController.resetPanOnly();
      } else {
        _zoomController.reset();
      }
    }
    if (bookChanged) {
      _turnController.clearSheets();
      _measuredSizes.clear();
      _pageCrops.clear();
    }
    if (effectChanged) {
      if (widget.style.effect == PageTurnEffect.curl) {
        unawaited(PageCurlProgram.ensureLoaded());
        _scheduleSheets();
      } else {
        _turnController.clearSheets();
      }
    } else if (bookChanged ||
        spreadChanged ||
        neighboursChanged ||
        layoutChanged ||
        directionChanged) {
      _scheduleSheets();
    }
  }

  // ---- 数据桥接与预解码 ----

  String _resolveSourceKey() =>
      ScopedSourceScope.readOf(context) ??
      ref.read(activeSourceProvider).sourceKey;

  Uint8List? _lookupCachedPageBytes(int pageIndex) {
    if (!mounted) return null;
    final sourceKey = _resolveSourceKey();
    return ref.read(readerCachedPageLookupProvider(sourceKey))(
      widget.bookId,
      pageIndex + 1,
    );
  }

  Future<Uint8List?> _loadPageBytes(String bookId, int pageIndex) {
    if (!mounted) return Future<Uint8List?>.value();
    final sourceKey = _resolveSourceKey();
    return loadReaderPageBytesOrNull(ref, (
      sourceKey: sourceKey,
      bookId: bookId,
      page: pageIndex + 1,
    ));
  }

  void _scheduleSheets() {
    final bookId = widget.bookId;
    _turnController.scheduleSheets(
      bookId: bookId,
      effect: widget.style.effect,
      collectPages: () => <int>{
        ...widget.spread,
        ...?widget.nextSpread,
        ...?widget.previousSpread,
      },
      isWanted: () =>
          mounted &&
          widget.bookId == bookId &&
          widget.style.effect == PageTurnEffect.curl,
    );
  }

  // ---- 几何与卷页规划 ----

  ({int width, int height}) _pageDimensions(int index) => resolvePageDimensions(
    widget.pages[index],
    decodedImage: _turnController.sheets.imageFor(index),
    measured: _measuredSizes[index],
    crop: widget.trimBorders ? _pageCrops[index] : null,
  );

  SpreadFrame _frameFor(
    List<int> spread,
    SizeD viewport, {
    bool applyZoom = true,
    PageHalf half = PageHalf.full,
  }) {
    final frame = buildSpreadFrame(
      spread: spread,
      viewport: viewport,
      dimensionsAt: _pageDimensions,
      rightToLeft: widget.rightToLeft,
      fit: widget.fit,
      mode: _engineMode,
      doublePage: widget.doublePage,
      zoomFactor: applyZoom ? _zoomController.zoom : 1,
      panX: applyZoom ? _zoomController.pan.dx : 0,
      panY: applyZoom ? _zoomController.pan.dy : 0,
      half: half,
    );
    if (applyZoom) {
      _zoomController.syncLayout(frame, viewport);
    }
    return frame;
  }

  CurlPlan? _planFor(bool forward) {
    if (widget.style.effect != PageTurnEffect.curl) return null;
    if (_viewport.isEmpty) return null;
    final before = forward ? widget.spread : widget.previousSpread;
    final after = forward ? widget.nextSpread : widget.spread;
    if (before == null || after == null) return null;
    final beforeHalf = forward ? widget.pageHalf : widget.previousPageHalf;
    final afterHalf = forward ? widget.nextPageHalf : widget.pageHalf;
    return CurlPlan.between(
      before: _frameFor(before, _viewport, applyZoom: false, half: beforeHalf),
      after: _frameFor(after, _viewport, applyZoom: false, half: afterHalf),
      forward: forward,
      rightToLeft: widget.rightToLeft,
      viewportWidth: _viewport.width,
    );
  }

  // ---- 手势仲裁转发 ----

  void _handleDoubleTapZoom(Offset focal) {
    if (!mounted) return;
    _zoomController.toggleDoubleTapZoom(
      focal: focal,
      viewport: _viewport,
      fit: widget.fit,
      mode: _engineMode,
      motion: AppMotion.of(context),
    );
  }

  void _onScaleStart(ScaleStartDetails details) => _gestureArbiter.onScaleStart(
    details,
    viewport: _viewport,
    fit: widget.fit,
    mode: _engineMode,
    style: widget.style,
  );

  void _onScaleUpdate(ScaleUpdateDetails details) =>
      _gestureArbiter.onScaleUpdate(
        details,
        viewport: _viewport,
        fit: widget.fit,
        mode: _engineMode,
        rightToLeft: widget.rightToLeft,
        hasNeighbour: (bool forward) =>
            (forward ? widget.nextSpread : widget.previousSpread) != null,
        planBuilder: _planFor,
      );

  void _onScaleEnd(ScaleEndDetails details) => _gestureArbiter.onScaleEnd(
    details,
    baseDuration: widget.style.duration,
    rightToLeft: widget.rightToLeft,
  );

  // ---- 构建 ----

  Widget _spreadRow(SpreadFrame frame) => buildReaderSpreadRow(
    bookId: widget.bookId,
    palette: widget.palette,
    trimBorders: widget.trimBorders,
    sheets: _turnController.sheets,
    frame: frame,
  );

  @override
  Widget build(BuildContext context) {
    final turning = _turnController.isTurning;
    final neighbour = turning
        ? (_turnController.forward ? widget.nextSpread : widget.previousSpread)
        : null;
    probePageMetrics(
      context: context,
      ref: ref,
      bookId: widget.bookId,
      pages: widget.pages,
      indices: <int>[...widget.spread, ...?neighbour],
      trimBorders: widget.trimBorders,
      sizeCache: _measuredSizes,
      cropCache: _pageCrops,
    );

    return LayoutBuilder(
      builder: (BuildContext context, BoxConstraints constraints) {
        final viewport = SizeD(constraints.maxWidth, constraints.maxHeight);
        _viewport = viewport;
        final frame = _frameFor(widget.spread, viewport, half: widget.pageHalf);
        final neighbourHalf = _turnController.forward
            ? widget.nextPageHalf
            : widget.previousPageHalf;
        final neighbourFrame = neighbour == null
            ? null
            : _frameFor(
                neighbour,
                viewport,
                applyZoom: false,
                half: neighbourHalf,
              );

        return Listener(
          key: const Key('reader-tap-layer'),
          onPointerDown: _tapDispatcher.onPointerDown,
          onPointerUp: (PointerUpEvent event) => _tapDispatcher.onPointerUp(
            event,
            viewport: _viewport,
            tapZone: widget.tapZone,
            rightToLeft: widget.rightToLeft,
            doubleTapZoom: widget.doubleTapZoom,
          ),
          onPointerCancel: _tapDispatcher.onPointerCancel,
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onScaleStart: _onScaleStart,
            onScaleUpdate: _onScaleUpdate,
            onScaleEnd: _onScaleEnd,
            child: Stack(
              children: turning
                  ? buildReaderTurningLayers(
                      bookId: widget.bookId,
                      palette: widget.palette,
                      trimBorders: widget.trimBorders,
                      rightToLeft: widget.rightToLeft,
                      frame: frame,
                      neighbourFrame: neighbourFrame,
                      turn: _turnController,
                      buildSpreadRow: _spreadRow,
                      positionFrame: positionReaderSpreadFrame,
                    )
                  : <Widget>[
                      positionReaderSpreadFrame(frame, _spreadRow(frame)),
                    ],
            ),
          ),
        );
      },
    );
  }
}

bool _sameOptionalSpread(List<int>? a, List<int>? b) {
  if (a == null || b == null) return a == b;
  return _sameSpread(a, b);
}

bool _sameSpread(List<int> a, List<int> b) {
  if (a.length != b.length) return false;
  for (var i = 0; i < a.length; i++) {
    if (a[i] != b[i]) return false;
  }
  return true;
}
