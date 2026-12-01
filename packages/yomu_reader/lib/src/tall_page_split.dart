/// 超长单页（如整话拼接成单页的条漫 PDF）的智能虚拟分页算法。
///
/// 将高宽比超过阈值的超长物理页切分为连续无缝的正常比例虚拟页，
/// 并优先将落刀点吸附到分镜间的纯色留白带（gutter），尽量不截断对话框或画面主体。
library;

import 'dart:math' as math;

import 'package:yomu_reader/src/tall_page_slice.dart';

export 'package:yomu_reader/src/tall_page_slice.dart';

/// 判断单页尺寸是否属于需要自动虚拟分页的超长条漫页。
bool shouldSplitTallPdfPage({
  required int widthPt,
  required int heightPt,
  double triggerAspect = kTallPageSplitTriggerAspect,
}) => widthPt > 0 && heightPt > 0 && (heightPt / widthPt) > triggerAspect;

/// 将一页物理 PDF 按高宽比与可选留白带列表切分为无缝连续的 [PdfPageSlice]。
///
/// 不变量：
/// - 尺寸非法或未超阈值时返回 1 个 `isFullPage == true` 的整页切片；
/// - 发生切分时，所有片段严格无缝覆盖 `[0, heightPt)` 且每片高度 > 0；
/// - 若提供 [gutters]，优先将切分点吸附到候选窗口内较宽的留白中心，避免拦腰截断分镜。
List<PdfPageSlice> computeTallPdfPageSlices({
  required int physicalPageNumber,
  required int widthPt,
  required int heightPt,
  List<TallPageGutterBand> gutters = const <TallPageGutterBand>[],
  double triggerAspect = kTallPageSplitTriggerAspect,
  double targetSliceAspect = kTallPageTargetSliceAspect,
  double minSliceAspect = kTallPageMinSliceAspect,
  double maxSliceAspect = kTallPageMaxSliceAspect,
}) {
  final safeW = widthPt > 0 ? widthPt : 1;
  final safeH = heightPt > 0 ? heightPt : 1;
  if (!shouldSplitTallPdfPage(
    widthPt: widthPt,
    heightPt: heightPt,
    triggerAspect: triggerAspect,
  )) {
    return List<PdfPageSlice>.unmodifiable(<PdfPageSlice>[
      PdfPageSlice(
        physicalPageNumber: physicalPageNumber,
        sliceIndex: 0,
        topPt: 0,
        bottomPt: safeH,
        pageWidthPt: safeW,
        pageHeightPt: safeH,
      ),
    ]);
  }

  final targetH = (widthPt * targetSliceAspect).round().clamp(1, heightPt);
  final minH = (widthPt * minSliceAspect).round().clamp(1, targetH);
  final maxH = (widthPt * maxSliceAspect).round().clamp(targetH, heightPt);
  final searchRadius = (targetH * kTallPageGutterSearchFraction).round();

  final cleanGutters = _normalizeGutters(gutters, heightPt);
  if (cleanGutters.isEmpty) {
    return _buildUniformSlices(
      physicalPageNumber: physicalPageNumber,
      widthPt: widthPt,
      heightPt: heightPt,
      targetH: targetH,
      maxH: maxH,
    );
  }

  final cuts = <int>[0];
  var cursor = 0;
  while (heightPt - cursor > maxH) {
    final remaining = heightPt - cursor;
    // 剩余不足一片半~两片时，居中对半切并尝试吸附留白，避免末尾残留极薄碎片。
    if (remaining <= targetH + minH) {
      final ideal = cursor + remaining ~/ 2;
      final lo = math.max(cursor + minH, ideal - searchRadius);
      final hi = math.min(heightPt - minH, ideal + searchRadius);
      final cut = _pickBestGutterCut(
        gutters: cleanGutters,
        idealCut: ideal,
        lo: lo,
        hi: hi,
        widthPt: widthPt,
      );
      cuts.add(cut);
      cursor = cut;
      break;
    }

    final ideal = cursor + targetH;
    final lo = math.max(cursor + minH, ideal - searchRadius);
    final hi = math.min(
      math.min(cursor + maxH, heightPt - minH),
      ideal + searchRadius,
    );
    final cut = _pickBestGutterCut(
      gutters: cleanGutters,
      idealCut: ideal,
      lo: lo,
      hi: hi,
      widthPt: widthPt,
    );
    if (cut <= cursor) break;
    cuts.add(cut);
    cursor = cut;
  }
  cuts.add(heightPt);

  final out = <PdfPageSlice>[];
  for (var i = 0; i < cuts.length - 1; i++) {
    final top = cuts[i];
    final bottom = cuts[i + 1];
    if (bottom <= top) continue;
    out.add(
      PdfPageSlice(
        physicalPageNumber: physicalPageNumber,
        sliceIndex: out.length,
        topPt: top,
        bottomPt: bottom,
        pageWidthPt: widthPt,
        pageHeightPt: heightPt,
      ),
    );
  }
  return List<PdfPageSlice>.unmodifiable(out);
}

List<PdfPageSlice> _buildUniformSlices({
  required int physicalPageNumber,
  required int widthPt,
  required int heightPt,
  required int targetH,
  required int maxH,
}) {
  var count = (heightPt / targetH).round().clamp(2, 200);
  if (heightPt / count > maxH) {
    count = (heightPt / maxH).ceil().clamp(2, 200);
  }
  final out = <PdfPageSlice>[];
  for (var i = 0; i < count; i++) {
    final top = (i * heightPt) ~/ count;
    final bottom = ((i + 1) * heightPt) ~/ count;
    if (bottom <= top) continue;
    out.add(
      PdfPageSlice(
        physicalPageNumber: physicalPageNumber,
        sliceIndex: out.length,
        topPt: top,
        bottomPt: bottom,
        pageWidthPt: widthPt,
        pageHeightPt: heightPt,
      ),
    );
  }
  return List<PdfPageSlice>.unmodifiable(out);
}

List<TallPageGutterBand> _normalizeGutters(
  List<TallPageGutterBand> raw,
  int heightPt,
) {
  final out = <TallPageGutterBand>[];
  for (final g in raw) {
    final s = g.startPt.clamp(0, heightPt);
    final e = g.endPt.clamp(0, heightPt);
    if (e > s) {
      out.add(TallPageGutterBand(startPt: s, endPt: e));
    }
  }
  out.sort((a, b) => a.startPt.compareTo(b.startPt));
  return out;
}

int _pickBestGutterCut({
  required List<TallPageGutterBand> gutters,
  required int idealCut,
  required int lo,
  required int hi,
  required int widthPt,
}) {
  if (lo >= hi) return idealCut.clamp(math.min(lo, hi), math.max(lo, hi));
  final maxBonusThickness = widthPt * 0.25;
  int? bestCut;
  var bestScore = double.negativeInfinity;

  for (final band in gutters) {
    if (band.endPt <= lo) continue;
    if (band.startPt >= hi) break;
    // 在留白带与搜索窗口的交集内取中心，避免把落刀点夹出留白本身。
    final overlapStart = math.max(band.startPt, lo);
    final overlapEnd = math.min(band.endPt, hi);
    if (overlapEnd <= overlapStart) continue;
    final candidate = band.centerPt.clamp(overlapStart, overlapEnd);
    final thickness = math.min(band.thicknessPt.toDouble(), maxBonusThickness);
    final distance = (candidate - idealCut).abs().toDouble();
    final score = thickness * 3.0 - distance * 0.5;
    if (score > bestScore) {
      bestScore = score;
      bestCut = candidate;
    }
  }
  return bestCut ?? idealCut.clamp(lo, hi);
}

/// 将 1 基物理 PDF 页码映射到其在虚拟页列表中的首个 1 基页码（供大纲与旧进度迁移）。
int remapPhysicalPageToVirtual(int physicalPage, List<PdfPageSlice> slices) {
  if (slices.isEmpty) return 1;
  for (var i = 0; i < slices.length; i++) {
    if (slices[i].physicalPageNumber >= physicalPage) {
      return i + 1;
    }
  }
  return slices.length;
}

/// 判断整本书的页集合是否属于超长条漫型作品（用于「跟随书籍」自动切纵向滚动）。
///
/// 满足以下任一条件即为条漫：
/// 1. 存在由超长单页虚拟切分而来的页（`fromTallStrip == true`）；
/// 2. 已知尺寸的页中，超过一半的高宽比大于 [triggerAspect]。
bool isTallStripBookPages(
  Iterable<({int? width, int? height, bool fromTallStrip})> pages, {
  double triggerAspect = kTallPageSplitTriggerAspect,
}) {
  var known = 0;
  var tall = 0;
  for (final p in pages) {
    if (p.fromTallStrip) return true;
    final w = p.width;
    final h = p.height;
    if (w != null && h != null && w > 0 && h > 0) {
      known++;
      if (h / w > triggerAspect) tall++;
    }
  }
  return known > 0 && tall * 2 >= known;
}
