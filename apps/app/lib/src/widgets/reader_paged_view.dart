import 'dart:async';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/gestures.dart' show kDoubleTapTimeout;
import 'package:flutter/physics.dart' show SpringSimulation;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:yomu_design_system/yomu_design_system.dart';
import 'package:yomu_domain/yomu_domain.dart';
import 'package:yomu/src/data/shelf_failure.dart';
import 'package:yomu/src/providers/active_source_provider.dart';
import 'package:yomu/src/providers/reader_providers.dart';
import 'package:yomu/src/widgets/page_curl.dart';
import 'package:yomu/src/widgets/reader_page.dart';
import 'package:yomu/src/widgets/reader_page_metrics.dart';
import 'package:yomu/src/widgets/reader_palette.dart';
import 'package:yomu/src/widgets/scoped_source_scope.dart';
import 'package:yomu_reader/yomu_reader.dart';
import 'package:material_ui/material_ui.dart';

part 'reader_curl_face_fade.dart';
part 'reader_curl_plan.dart';
part 'reader_page_turn.dart';
part 'reader_tap_dispatch.dart';
part 'reader_turn_layers.dart';
part 'reader_zoom.dart';

/// 一次翻页所处的阶段。
enum _TurnPhase { idle, dragging, settling }

/// 单页 / 双页的绘制层。
///
/// 一个"跨页"就是屏幕上要同时显示的那 1–2 页；单页模式只是长度为 1 的特例，
/// 所以缩放、平移、点击区、图片加载都在这里共用一套，不用写两遍。
/// 翻页/进度/模式切换由 `ReaderScreen` 管——这里只负责"把当前的跨页画好"。
///
/// 翻页动画在 `reader_page_turn.dart`：单页模式卷走当前页 / 卷回上一页；
/// 双页模式像真书一样，半边页铰接在书脊上翻过去，纸背就是下一屏的那一页。
/// 只有当前被掀起的那张纸位图没就绪、或屏的页数变了（单页↔双页）时才退化成平移；
/// 相邻屏还在加载**不算**退化——纸背暂用白纸，掀开后露出的就是它的加载态。
/// 缩放、平移与双击缩放在 `reader_zoom.dart`。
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
    this.invertTapZones = false,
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

  /// 点击区预设、反转与双击缩放（RDR-07）。由宿主从 `ReaderPrefs` 传进来，
  /// 这一层不认识偏好存储。
  final TapZonePreset tapZone;
  final bool invertTapZones;
  final bool doubleTapZoom;

  /// 自动裁掉页图白边（UI-P3-10）。
  final bool trimBorders;

  @override
  ReaderPagedViewState createState() => ReaderPagedViewState();
}

class ReaderPagedViewState extends ConsumerState<ReaderPagedView>
    with TickerProviderStateMixin, _PageTurn, _TapDispatch, _Zoom {
  // 手势回调里拿不到 LayoutBuilder 的 constraints，所以 build 时缓存一份：
  // 缩放要以焦点为基准，需要"缩放前的有效比例 + 内容左上角"。
  int _pageWidth = kFallbackPageWidth;
  int _pageHeight = kFallbackPageHeight;
  SizeD _viewport = const SizeD(0, 0);
  final Map<int, ({int width, int height})> _measuredSizes =
      <int, ({int width, int height})>{};
  final Map<int, BorderCrop> _pageCrops = <int, BorderCrop>{};

  /// 交给引擎的阅读模式：双页时引擎会忽略 [ReaderPagedView.fit]。
  @override
  ReadingMode get _engineMode =>
      widget.doublePage ? ReadingMode.doublePage : ReadingMode.paged;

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
      // 适配方式/单双页/换书，旧缩放/平移不再成立。
      _resetZoom();
    } else if (spreadChanged) {
      if (widget.lockZoom) {
        // 保留缩放倍数，但把位置夹回中间：上一页的平移区间未必还成立。
        setState(() => _pan = Offset.zero);
      } else {
        _resetZoom();
      }
    }
    if (bookChanged) {
      _sheets.clear();
      _measuredSizes.clear();
      _pageCrops.clear();
    }
    if (effectChanged) {
      if (widget.style.effect == PageTurnEffect.curl) {
        unawaited(PageCurlProgram.ensureLoaded());
        _scheduleSheets();
      } else {
        _sheets.clear();
      }
    } else if (bookChanged ||
        spreadChanged ||
        neighboursChanged ||
        layoutChanged ||
        directionChanged) {
      _scheduleSheets();
    }
  }

  static bool _sameOptionalSpread(List<int>? a, List<int>? b) {
    if (a == null || b == null) return a == b;
    return _sameSpread(a, b);
  }

  static bool _sameSpread(List<int> a, List<int> b) {
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (a[i] != b[i]) return false;
    }
    return true;
  }

  // ---- 布局 ----

  ({int width, int height}) _pageDimensions(int index) => resolvePageDimensions(
    widget.pages[index],
    decodedImage: _sheets.imageFor(index),
    measured: _measuredSizes[index],
    crop: widget.trimBorders ? _pageCrops[index] : null,
  );

  @override
  _SpreadFrame _frameFor(
    List<int> spread,
    SizeD viewport, {
    bool applyZoom = true,
    PageHalf half = PageHalf.full,
  }) {
    final frame = _buildSpreadFrame(
      spread: spread,
      viewport: viewport,
      dimensionsAt: _pageDimensions,
      rightToLeft: widget.rightToLeft,
      fit: widget.fit,
      mode: _engineMode,
      doublePage: widget.doublePage,
      zoomFactor: applyZoom ? _zoom : 1,
      panX: applyZoom ? _pan.dx : 0,
      panY: applyZoom ? _pan.dy : 0,
      half: half,
    );
    if (applyZoom) {
      var totalWidth = 0;
      var maxHeight = 0;
      for (final index in frame.order) {
        totalWidth += frame.sizes[index]!;
        final h = _pageDimensions(index).height;
        if (h > maxHeight) maxHeight = h;
      }
      _pageWidth = totalWidth > 0 ? totalWidth : kFallbackPageWidth;
      _pageHeight = maxHeight > 0 ? maxHeight : kFallbackPageHeight;
      // 记住"哪个方向溢出"和"平移能走多远"：手势回调里拿不到 constraints，
      // 而夹紧区间必须和引擎一致，否则会出现拖过头的粘滞。
      _currentScale = frame.layout.scale;
      _contentLeft = frame.content.left;
      _contentTop = frame.content.top;
      _overflowX = frame.content.width > viewport.width + 0.5;
      _overflowY = frame.content.height > viewport.height + 0.5;
      _panMinX = _overflowX ? viewport.width - frame.content.width : 0;
      _panMinY = _overflowY ? viewport.height - frame.content.height : 0;
    }
    return frame;
  }

  @override
  Widget _spreadRow(_SpreadFrame frame) => Row(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: <Widget>[
      for (final index in frame.order)
        Expanded(
          flex: frame.sizes[index]!,
          child: ReaderPage(
            bookId: widget.bookId,
            pageIndex: index,
            palette: widget.palette,
            decodedImage: _sheets.imageFor(index),
            trimBorders: widget.trimBorders,
            half: frame.half,
          ),
        ),
    ],
  );

  @override
  Positioned _positioned(_SpreadFrame frame, Widget child) => Positioned(
    left: frame.content.left,
    top: frame.content.top,
    width: frame.content.width,
    height: frame.content.height,
    child: child,
  );

  @override
  Widget build(BuildContext context) {
    final turning = _phase != _TurnPhase.idle;
    final neighbour = turning
        ? (_forward ? widget.nextSpread : widget.previousSpread)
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
        final neighbourHalf = _forward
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
          onPointerDown: _onPointerDown,
          onPointerUp: _onPointerUp,
          onPointerCancel: _onPointerCancel,
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onScaleStart: _onScaleStart,
            onScaleUpdate: _onScaleUpdate,
            onScaleEnd: _onScaleEnd,
            child: Stack(
              children: turning
                  ? _turningLayers(frame, neighbourFrame)
                  : <Widget>[_positioned(frame, _spreadRow(frame))],
            ),
          ),
        );
      },
    );
  }
}
