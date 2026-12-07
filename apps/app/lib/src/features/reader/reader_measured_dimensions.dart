import 'package:yomu_domain/yomu_domain.dart';

/// 阅读器运行时补充的页宽高表（0 基物理页索引 → 显示宽高）。
///
/// 解决以下场景下初始页表 `width / height` 缺失导致宽页自动切分失效的问题：
/// - 超过初始嗅探预算（如第 65 页及以后）的本地归档页；
/// - 外部散图目录（SAF / WebDAV / SMB）或服务端未返回宽高的页；
/// - 经平台原生解码器回退识别的非常规格式页。
///
/// 只填补原始 `PageInfo` 缺失宽高的页，绝不覆写已声明的元数据尺寸。
final class ReaderMeasuredDimensions {
  final Map<int, ({int width, int height})> _sizes =
      <int, ({int width, int height})>{};

  bool get isEmpty => _sizes.isEmpty;

  int get length => _sizes.length;

  void clear() => _sizes.clear();

  /// 记录第 [physicalIndex] 页（0 基）测得的显示宽高；仅在新增或数值变化时返回 `true`。
  bool record(int physicalIndex, int width, int height) {
    if (physicalIndex < 0 || width <= 0 || height <= 0) return false;
    final existing = _sizes[physicalIndex];
    if (existing != null &&
        existing.width == width &&
        existing.height == height) {
      return false;
    }
    _sizes[physicalIndex] = (width: width, height: height);
    return true;
  }

  /// 第 [physicalIndex] 页是否已有可用宽高（元数据自带或运行时已测出）。
  bool hasKnownDimensions(List<PageInfo> pages, int physicalIndex) {
    if (physicalIndex < 0 || physicalIndex >= pages.length) return true;
    final info = pages[physicalIndex];
    if ((info.width ?? 0) > 0 && (info.height ?? 0) > 0) return true;
    return _sizes.containsKey(physicalIndex);
  }

  /// 将运行时测得的宽高合并回页列表；若没有任何未知页被补齐则原样返回 [pages]。
  List<PageInfo> applyTo(List<PageInfo> pages) {
    if (_sizes.isEmpty || pages.isEmpty) return pages;

    List<PageInfo>? merged;
    for (var i = 0; i < pages.length; i++) {
      final info = pages[i];
      if ((info.width ?? 0) > 0 && (info.height ?? 0) > 0) continue;
      final measured = _sizes[i];
      if (measured == null) continue;
      merged ??= List<PageInfo>.of(pages);
      merged[i] = PageInfo(
        number: info.number,
        width: measured.width,
        height: measured.height,
        mediaType: info.mediaType,
        sizeBytes: info.sizeBytes,
        fromTallStrip: info.fromTallStrip,
      );
    }
    return merged ?? pages;
  }
}
