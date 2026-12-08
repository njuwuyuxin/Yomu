import 'dart:ui' show Rect;

import 'package:yomu/src/widgets/reader_page.dart'
    show kFallbackPageHeight, kFallbackPageWidth;
import 'package:yomu_reader/yomu_reader.dart';

/// 双页展开时半边书页的几何与源图矩形（宽页跨页图时 `clip` 为半页、`image` 为整张宽页）。
///
/// [half] 是这一格只画整张图的哪一半：宽幅合扫页拆开后，同一张物理图会出现在
/// 两个相邻格子里，各画一半；这时 `image` 是整张原图的两倍宽（见
/// [SpreadFrame.halfTextureRect]）。
typedef HalfSheet = ({
  int page,
  int physicalPage,
  Rect clip,
  Rect image,
  PageHalf half,
});

/// 一屏（1–2 页）的绘制矩形、页序与聚合逻辑像素尺寸。
final class SpreadFrame {
  const SpreadFrame({
    required this.order,
    required this.sizes,
    required this.totalWidth,
    required this.maxHeight,
    required this.layout,
    required this.content,
    required this.slots,
    required this.halves,
    this.physicalIndices = const <int, int>{},
    this.wideSolo = false,
  });

  final List<int> order;
  final Map<int, int> sizes;
  final int totalWidth;
  final int maxHeight;
  final PagedLayout layout;
  final Rect content;

  /// 每一页在画布上的矩形（按宽度比例切分 [content]）。
  final Map<int, Rect> slots;

  /// 每一页的显示半幅（宽幅合扫页拆开后只画一半）。
  final Map<int, PageHalf> halves;

  /// 每一页（虚拟页下标）对应的 0 基物理页下标。
  final Map<int, int> physicalIndices;

  /// 双页模式下单独占满整屏的一张宽页跨页图：翻页时按书脊对半铰接卷曲，不退化为平移。
  final bool wideSolo;

  /// 该页在这一屏里的显示半幅。
  PageHalf halfOf(int index) => halves[index] ?? PageHalf.full;

  /// 该页（虚拟页下标）对应的 0 基物理页下标。
  int physicalOf(int index) => physicalIndices[index] ?? index;

  /// 半幅页在"整张原图"坐标系里的纹理矩形：画布矩形 ×2 并向左/右展开。
  static Rect halfTextureRect(Rect rect, PageHalf half) => switch (half) {
    PageHalf.full => rect,
    PageHalf.left => Rect.fromLTWH(
      rect.left,
      rect.top,
      rect.width * 2,
      rect.height,
    ),
    PageHalf.right => Rect.fromLTWH(
      rect.left - rect.width,
      rect.top,
      rect.width * 2,
      rect.height,
    ),
  };

  /// 若这一屏对应摊开的双页书本（两张单页，或双页模式下的一张宽页跨页图），
  /// 返回（左半页, 右半页）；单独居中页（如封面）返回 null。
  (HalfSheet, HalfSheet)? get openBookHalves {
    if (order.length == 2) {
      final left = order[0];
      final right = order[1];
      final leftRect = slots[left]!;
      final rightRect = slots[right]!;
      if (leftRect.isEmpty || rightRect.isEmpty) return null;
      final leftHalf = halfOf(left);
      final rightHalf = halfOf(right);
      return (
        (
          page: left,
          physicalPage: physicalOf(left),
          clip: leftRect,
          image: halfTextureRect(leftRect, leftHalf),
          half: leftHalf,
        ),
        (
          page: right,
          physicalPage: physicalOf(right),
          clip: rightRect,
          image: halfTextureRect(rightRect, rightHalf),
          half: rightHalf,
        ),
      );
    }
    if (wideSolo && order.length == 1) {
      final page = order.first;
      final full = slots[page]!;
      if (full.isEmpty) return null;
      final midX = full.center.dx;
      final physical = physicalOf(page);
      return (
        (
          page: page,
          physicalPage: physical,
          clip: Rect.fromLTRB(full.left, full.top, midX, full.bottom),
          image: full,
          half: PageHalf.left,
        ),
        (
          page: page,
          physicalPage: physical,
          clip: Rect.fromLTRB(midX, full.top, full.right, full.bottom),
          image: full,
          half: PageHalf.right,
        ),
      );
    }
    return null;
  }
}

/// 根据跨页每页的有效像素尺寸，纯计算外接内容框与各页 slot 矩形。
///
/// [halfAt] 按**虚拟页下标**返回该页的显示半幅：宽幅合扫页被拆开后，一屏里可能
/// 左边是某张宽图的右半、右边是下一张独立页；因此半幅必须逐页解析，
/// 不能"整屏共用一个半幅"。
SpreadFrame buildSpreadFrame({
  required List<int> spread,
  required SizeD viewport,
  required ({int width, int height}) Function(int index) dimensionsAt,
  required bool rightToLeft,
  required FitMode fit,
  required ReadingMode mode,
  required bool doublePage,
  required double zoomFactor,
  required double panX,
  required double panY,
  PageHalf Function(int index)? halfAt,
  int Function(int index)? physicalIndexAt,
}) {
  final order = visualOrder(spread, rightToLeft: rightToLeft);
  final halves = <int, PageHalf>{};
  final physicalIndices = <int, int>{};
  final sizes = <int, int>{};
  var totalWidth = 0;
  var maxHeight = 0;
  for (final index in order) {
    final half = halfAt?.call(index) ?? PageHalf.full;
    halves[index] = half;
    physicalIndices[index] = physicalIndexAt?.call(index) ?? index;
    final dims = dimensionsAt(index);
    final w = half.effectiveWidth(dims.width);
    sizes[index] = w;
    totalWidth += w;
    if (dims.height > maxHeight) maxHeight = dims.height;
  }
  if (totalWidth <= 0) totalWidth = kFallbackPageWidth;
  if (maxHeight <= 0) maxHeight = kFallbackPageHeight;
  final layout = computePagedLayout(
    pageWidth: totalWidth,
    pageHeight: maxHeight,
    viewport: viewport,
    fit: fit,
    mode: mode,
    zoomFactor: zoomFactor,
    panX: panX,
    panY: panY,
  );
  final content = Rect.fromLTWH(
    layout.content.left,
    layout.content.top,
    layout.content.width,
    layout.content.height,
  );
  // 每页按宽度比例占一格、竖直居中（和 contain 的图严格对齐，卷页起手才不跳）。
  final slots = <int, Rect>{};
  final scale = totalWidth <= 0 ? 0.0 : content.width / totalWidth;
  var left = content.left;
  for (final index in order) {
    final w = sizes[index]! * scale;
    final h = dimensionsAt(index).height * scale;
    final fitted = h <= 0 || h > content.height ? content.height : h;
    final top = content.top + (content.height - fitted) / 2;
    slots[index] = Rect.fromLTWH(left, top, w, fitted);
    left += w;
  }
  final soloDims = order.length == 1 ? dimensionsAt(order.first) : null;
  final soloHalf = order.isEmpty ? PageHalf.full : halves[order.first]!;
  // 已经被拆开的半页不再算"宽页跨页图"：它的单屏原因就是拆分本身。
  final wideSolo =
      doublePage &&
      soloDims != null &&
      !soloHalf.isSplit &&
      PageAspect(
        width: soloDims.width.toDouble(),
        height: soloDims.height.toDouble(),
      ).isWide();
  return SpreadFrame(
    order: order,
    sizes: sizes,
    totalWidth: totalWidth,
    maxHeight: maxHeight,
    layout: layout,
    content: content,
    slots: slots,
    wideSolo: wideSolo,
    halves: halves,
    physicalIndices: physicalIndices,
  );
}

/// 一次卷页要画什么：被卷的纸、纸背、垫在下面的页，以及手指运动。
///
/// 把"翻之前的屏 A"和"翻之后的屏 B"统一起来看（往前翻 A = 当前、B = 下一屏；
/// 往回翻 A = 上一屏、B = 当前，路径倒放）：
/// - 单页：卷的是 A 那页，下面垫 B 那页；纸背是纸底色 + 透印。
/// - 双页（含双页与宽页跨页图互翻）：卷的是 A 掀起那一侧的半页（RTL 左半、LTR 右半），
///   铰接在书脊上，翻过去平落在另一半；纸背就是 B 同侧落地的那半页。下面垫 B 掀起侧 + A 落地侧。
final class CurlPlan {
  const CurlPlan({
    required this.sheetPage,
    int? sheetPhysicalPage,
    required this.sheetRect,
    required this.sheetUvRect,
    required this.backPage,
    int? backPhysicalPage,
    required this.backRect,
    required this.backUvRect,
    required this.spineX,
    required this.motion,
    required this.under,
  }) : sheetPhysicalPage = sheetPhysicalPage ?? sheetPage,
       backPhysicalPage = backPhysicalPage ?? backPage;

  final int sheetPage;

  /// [sheetPage] 对应的 0 基物理页下标（用于稳定索引 `CurlSheets` 位图池，不受虚拟页重排影响）。
  final int sheetPhysicalPage;

  final Rect sheetRect;
  final Rect sheetUvRect;

  /// 纸背那页（双页），单页为 null。
  final int? backPage;

  /// [backPage] 对应的 0 基物理页下标；单页为 null。
  final int? backPhysicalPage;

  final Rect backRect;
  final Rect backUvRect;

  /// 书脊 x（画布坐标）：纸背沿它镜像。
  final double spineX;

  final CurlMotion motion;

  /// 垫在卷页下面的页与它们的裁剪/纹理矩形。
  final List<HalfSheet> under;

  /// 涉及到的全部虚拟页：纸面 + 纸背 + 露出的底层。
  Set<int> get pages => <int>{
    sheetPage,
    ?backPage,
    for (final slot in under) slot.page,
  };

  /// 涉及到的全部 0 基物理页（卷页位图缓存池的唯一索引口径）。
  Set<int> get physicalPages => <int>{
    sheetPhysicalPage,
    ?backPhysicalPage,
    for (final slot in under) slot.physicalPage,
  };

  /// 起手判定"这次能不能卷"至少要有的物理页位图：只要求当前屏幕上被掀起的那一页就绪。
  Set<int> get requiredPhysicalPages {
    final back = backPhysicalPage;
    if (back == null) return <int>{sheetPhysicalPage};
    return <int>{motion.forward ? sheetPhysicalPage : back};
  }

  /// 从屏 [before] 翻到屏 [after] 的卷页计划；封面等单双页宽度变化边界返回 null。
  static CurlPlan? between({
    required SpreadFrame before,
    required SpreadFrame after,
    required bool forward,
    required bool rightToLeft,
    required double viewportWidth,
  }) {
    final mirrored = !rightToLeft;
    final a = before;
    final b = after;

    // 摊开双页（两页并排或宽页跨页图）之间一律按书脊铰接卷页。
    final aHalves = a.openBookHalves;
    final bHalves = b.openBookHalves;
    if (aHalves != null && bHalves != null) {
      final (aLeft, aRight) = aHalves;
      final (bLeft, bRight) = bHalves;
      final lift = rightToLeft ? aLeft : aRight;
      final stay = rightToLeft ? aRight : aLeft;
      final reveal = rightToLeft ? bLeft : bRight;
      final back = rightToLeft ? bRight : bLeft;
      if (lift.clip.isEmpty) return null;
      return CurlPlan(
        sheetPage: lift.page,
        sheetPhysicalPage: lift.physicalPage,
        sheetRect: lift.clip,
        sheetUvRect: lift.image,
        backPage: back.page,
        backPhysicalPage: back.physicalPage,
        backRect: back.clip,
        backUvRect: back.image,
        spineX: mirrored ? lift.clip.left : lift.clip.right,
        motion: CurlMotion(
          forward: forward,
          width: lift.clip.width,
          height: lift.clip.height,
          exitX: lift.clip.width,
          hinged: true,
        ),
        under: <HalfSheet>[reveal, stay],
      );
    }

    if (a.order.length == 1 && b.order.length == 1) {
      final page = a.order.first;
      final rect = a.slots[page]!;
      if (rect.isEmpty) return null;
      final nextPage = b.order.first;
      final nextRect = b.slots[nextPage]!;
      final sheetUv = SpreadFrame.halfTextureRect(rect, a.halfOf(page));
      final nextUv = SpreadFrame.halfTextureRect(nextRect, b.halfOf(nextPage));
      final exitX = mirrored ? rect.right : viewportWidth - rect.left;
      return CurlPlan(
        sheetPage: page,
        sheetPhysicalPage: a.physicalOf(page),
        sheetRect: rect,
        sheetUvRect: sheetUv,
        backPage: null,
        backPhysicalPage: null,
        backRect: rect,
        backUvRect: sheetUv,
        spineX: mirrored ? rect.left : rect.right,
        motion: CurlMotion(
          forward: forward,
          width: rect.width,
          height: rect.height,
          exitX: exitX,
        ),
        under: <HalfSheet>[
          (
            page: nextPage,
            physicalPage: b.physicalOf(nextPage),
            clip: nextRect,
            image: nextUv,
            half: b.halfOf(nextPage),
          ),
        ],
      );
    }
    return null;
  }
}
