/// 超长单页虚拟分页的值对象、留白带定义与持久化 `entryName` 编解码。
library;

/// 触发超长单页虚拟分页的高宽比阈值（`height / width > 3.0`）。
const double kTallPageSplitTriggerAspect = 3.0;

/// 虚拟分页的目标单页高宽比（接近现代手机竖屏 / 单行本竖页比例）。
const double kTallPageTargetSliceAspect = 1.6;

/// 留白吸附允许的最小单片高宽比（避免切出过薄的碎片页）。
const double kTallPageMinSliceAspect = 0.85;

/// 留白吸附允许的最大单片高宽比（避免单页仍过长）。
const double kTallPageMaxSliceAspect = 2.4;

/// 围绕理想切分点向两侧搜索留白带的窗口比例（相对目标片高）。
const double kTallPageGutterSearchFraction = 0.35;

/// 原生探针扫描出的单条水平留白带（PDF 点坐标闭开区间 `[startPt, endPt)`）。
final class TallPageGutterBand {
  const TallPageGutterBand({required this.startPt, required this.endPt});

  final int startPt;
  final int endPt;

  int get thicknessPt => endPt - startPt;
  int get centerPt => (startPt + endPt) ~/ 2;

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      (other is TallPageGutterBand &&
          other.startPt == startPt &&
          other.endPt == endPt);

  @override
  int get hashCode => Object.hash(startPt, endPt);

  @override
  String toString() => 'TallPageGutterBand([$startPt, $endPt))';
}

/// 超长 PDF 物理页切分后的单个虚拟阅读页（连续闭开区间 `[topPt, bottomPt)`）。
final class PdfPageSlice {
  const PdfPageSlice({
    required this.physicalPageNumber,
    required this.sliceIndex,
    required this.topPt,
    required this.bottomPt,
    required this.pageWidthPt,
    required this.pageHeightPt,
  });

  /// 1 基物理 PDF 页码。
  final int physicalPageNumber;

  /// 该物理页内的 0 基分片序号。
  final int sliceIndex;

  /// 片段在物理页中的纵向起止位置（PDF 点，原点在页顶）。
  final int topPt;
  final int bottomPt;

  /// 所属物理页的原始宽高（PDF 点）。
  final int pageWidthPt;
  final int pageHeightPt;

  int get sliceHeightPt => bottomPt - topPt;

  double get clipTopFraction =>
      pageHeightPt <= 0 ? 0.0 : (topPt / pageHeightPt).clamp(0.0, 1.0);

  double get clipBottomFraction =>
      pageHeightPt <= 0 ? 1.0 : (bottomPt / pageHeightPt).clamp(0.0, 1.0);

  /// 未发生切分（整页完整对应 1 个虚拟页）。
  bool get isFullPage => topPt <= 0 && bottomPt >= pageHeightPt;

  /// 编码为可持久化到 `local_pages.entry_name` 的确定性字符串（无需数据库表迁移）。
  String toEntryName() {
    final base = 'page_${physicalPageNumber.toString().padLeft(4, '0')}.png';
    if (isFullPage) return base;
    return '$base#slice=$topPt,$bottomPt,$pageHeightPt';
  }

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      (other is PdfPageSlice &&
          other.physicalPageNumber == physicalPageNumber &&
          other.sliceIndex == sliceIndex &&
          other.topPt == topPt &&
          other.bottomPt == bottomPt &&
          other.pageWidthPt == pageWidthPt &&
          other.pageHeightPt == pageHeightPt);

  @override
  int get hashCode => Object.hash(
    physicalPageNumber,
    sliceIndex,
    topPt,
    bottomPt,
    pageWidthPt,
    pageHeightPt,
  );

  @override
  String toString() =>
      'PdfPageSlice(p$physicalPageNumber#$sliceIndex, '
      '[$topPt, $bottomPt) of ${pageWidthPt}x$pageHeightPt)';
}

/// 从持久化 `entryName` 解析出的 PDF 分片定位信息。
typedef ParsedPdfSliceEntry = ({
  int physicalPageNumber,
  int topPt,
  int bottomPt,
  int totalHeightPt,
});

final RegExp _sliceEntryPattern = RegExp(
  r'^page_(\d+)\.png#slice=(\d+),(\d+),(\d+)$',
);

/// 判断 `entryName` 是否表示经过虚拟切分的超长 PDF 片段。
bool isPdfSliceEntryName(String entryName) => entryName.contains('#slice=');

/// 解析形如 `page_0001.png#slice=0,1152,20549` 的虚拟分页键；非分片键返回 `null`。
ParsedPdfSliceEntry? parsePdfSliceEntryName(String entryName) {
  final match = _sliceEntryPattern.firstMatch(entryName);
  if (match == null) return null;
  final physicalPage = int.tryParse(match.group(1)!);
  final topPt = int.tryParse(match.group(2)!);
  final bottomPt = int.tryParse(match.group(3)!);
  final totalHeightPt = int.tryParse(match.group(4)!);
  if (physicalPage == null ||
      topPt == null ||
      bottomPt == null ||
      totalHeightPt == null ||
      physicalPage <= 0 ||
      totalHeightPt <= 0 ||
      topPt < 0 ||
      bottomPt <= topPt ||
      bottomPt > totalHeightPt) {
    return null;
  }
  return (
    physicalPageNumber: physicalPage,
    topPt: topPt,
    bottomPt: bottomPt,
    totalHeightPt: totalHeightPt,
  );
}
