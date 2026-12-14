import 'geometry.dart';

/// 单页适配方式。
enum FitMode {
  /// 整页可见（默认）。
  contain,

  /// 铺满屏幕：取两个方向里更大的比例，溢出的方向允许平移。
  cover,

  /// 宽度铺满，允许纵向滚动/裁切。
  fitWidth,

  /// 高度铺满。
  fitHeight,

  /// 1 物理像素对 1 逻辑像素。
  original,
}

/// 阅读模式。
enum ReadingMode { paged, doublePage, verticalScroll }

/// 一次布局计算的结果。
class PagedLayout {
  const PagedLayout({
    required this.scale,
    required this.minScale,
    required this.maxScale,
    required this.content,
  });

  /// 当前缩放（页面像素 → 逻辑像素）。
  final double scale;

  final double minScale;
  final double maxScale;

  /// 页面在视口中的绘制矩形（已含平移）。
  final RectD content;

  bool get isZoomedIn => scale > minScale * 1.001;

  @override
  String toString() =>
      'PagedLayout(scale: ${scale.toStringAsFixed(3)}, content: $content)';
}

/// 计算某个适配模式下的基准缩放。
///
/// [pageWidth] / [pageHeight] 是页面像素尺寸；[viewport] 是逻辑像素。
double fitScaleFor({
  required int pageWidth,
  required int pageHeight,
  required SizeD viewport,
  required FitMode mode,
}) {
  if (pageWidth <= 0 || pageHeight <= 0 || viewport.isEmpty) return 1;
  final scaleX = viewport.width / pageWidth;
  final scaleY = viewport.height / pageHeight;
  return switch (mode) {
    FitMode.contain => scaleX < scaleY ? scaleX : scaleY,
    FitMode.cover => scaleX > scaleY ? scaleX : scaleY,
    FitMode.fitWidth => scaleX,
    FitMode.fitHeight => scaleY,
    FitMode.original => 1.0,
  };
}

/// 计算 paged 模式下的绘制矩形。
///
/// 交互规则（与手势状态机配合，均有单测覆盖）：
/// 1. 缩放范围 `[fit, max(fit * 4, 1)]`；
/// 2. 内容超出视口时按 [pan] 平移并夹紧，保证不出现空白边；
/// 3. 内容小于视口时居中（忽略 pan）。
///
/// 双页模式一律按 [FitMode.contain]：一跨页两页并排，任何"铺满"都会把另一页裁掉。
PagedLayout computePagedLayout({
  required int pageWidth,
  required int pageHeight,
  required SizeD viewport,
  FitMode fit = FitMode.contain,
  ReadingMode mode = ReadingMode.paged,
  double zoomFactor = 1.0,
  double panX = 0,
  double panY = 0,
}) {
  final base = fitScaleFor(
    pageWidth: pageWidth,
    pageHeight: pageHeight,
    viewport: viewport,
    mode: mode == ReadingMode.doublePage ? FitMode.contain : fit,
  );
  final minScale = base;
  final maxScale = base * 4 > 1 ? base * 4 : 1.0;
  final scale = (base * zoomFactor).clamp(minScale, maxScale).toDouble();

  final contentWidth = pageWidth * scale;
  final contentHeight = pageHeight * scale;

  final double left;
  final double top;
  if (contentWidth <= viewport.width) {
    left = (viewport.width - contentWidth) / 2;
  } else {
    final minLeft = viewport.width - contentWidth;
    left = panX.clamp(minLeft, 0.0).toDouble();
  }
  if (contentHeight <= viewport.height) {
    top = (viewport.height - contentHeight) / 2;
  } else {
    final minTop = viewport.height - contentHeight;
    top = panY.clamp(minTop, 0.0).toDouble();
  }

  return PagedLayout(
    scale: scale,
    minScale: minScale,
    maxScale: maxScale,
    content: RectD(left, top, contentWidth, contentHeight),
  );
}

/// 内容是否在某个方向上溢出视口。
///
/// 溢出的方向要允许单指平移（例如"填满屏幕"的宽页纵向溢出、长条页横向溢出），
/// 手势层用它决定"这次拖动是平移还是翻页"。
bool contentOverflows(PagedLayout layout, SizeD viewport) =>
    layout.content.width > viewport.width + 0.5 ||
    layout.content.height > viewport.height + 0.5;

/// 以双指焦点为中心缩放后，内容的新左上角（视口坐标）。
///
/// 交互规则：缩放时**焦点下的那一块画面必须停在原地**。手势层把返回值当作
/// 下一次 [computePagedLayout] 的 `panX` / `panY`，就不会出现"不管手指在哪，
/// 画面都从左上角开始放大"。
///
/// - [contentLeft] / [contentTop]：缩放前内容的左上角（上一帧布局的
///   `content.left/top`，已经含平移与居中）；
/// - [scale] / [nextScale]：缩放前后的有效比例（不是 zoomFactor）；
/// - [focalX] / [focalY]：手势开始时的焦点；
/// - [focalDeltaX] / [focalDeltaY]：焦点相对手势起点的位移（单指拖动时就是平移）。
///
/// 推导：焦点处的内容坐标 `c = (focal - content) / scale`；缩放后要保持
/// `content' + c * nextScale = focal`，于是 `content' = focal - (focal - content) * ratio`。
({double left, double top}) zoomAboutFocal({
  required double contentLeft,
  required double contentTop,
  required double scale,
  required double nextScale,
  required double focalX,
  required double focalY,
  double focalDeltaX = 0,
  double focalDeltaY = 0,
}) {
  if (scale <= 0 || nextScale <= 0) {
    // 尺寸未知/视口为 0 的退化情况：只保留拖动位移，不让缩放把内容甩飞。
    return (left: contentLeft + focalDeltaX, top: contentTop + focalDeltaY);
  }
  final ratio = nextScale / scale;
  return (
    left: focalX - (focalX - contentLeft) * ratio + focalDeltaX,
    top: focalY - (focalY - contentTop) * ratio + focalDeltaY,
  );
}

/// 把焦点下的那一块画面送到视口中心后，内容的新左上角（视口坐标）。
///
/// 长按放大镜用：手指还按在原处，把按下的那一点送到视口中心，细节才不会被手指挡住
/// （[zoomAboutFocal] 让它留在手指下面，正好被手指盖住）。
/// 推导与 [zoomAboutFocal] 同源：焦点处的内容坐标 `c = (focal - content) / scale`，
/// 缩放后要让它落在视口中心，于是 `content' = center - c * nextScale`。
/// 贴近内容边缘时结果可能让内容露白边，由 [computePagedLayout] 的夹紧兜底。
({double left, double top}) zoomFocalToCenter({
  required double contentLeft,
  required double contentTop,
  required double scale,
  required double nextScale,
  required double focalX,
  required double focalY,
  required SizeD viewport,
}) {
  if (scale <= 0 || nextScale <= 0) {
    // 尺寸未知/视口为 0 的退化情况：保持原位，不产生 NaN。
    return (left: contentLeft, top: contentTop);
  }
  final ratio = nextScale / scale;
  return (
    left: viewport.width / 2 - (focalX - contentLeft) * ratio,
    top: viewport.height / 2 - (focalY - contentTop) * ratio,
  );
}
