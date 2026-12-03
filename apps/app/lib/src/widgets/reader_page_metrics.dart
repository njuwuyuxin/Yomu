import 'dart:ui' as ui;

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:yomu/src/providers/active_source_provider.dart';
import 'package:yomu/src/providers/reader_providers.dart';
import 'package:yomu/src/providers/source_scoped_providers.dart';
import 'package:yomu/src/widgets/reader_page.dart';
import 'package:yomu/src/widgets/scoped_source_scope.dart';
import 'package:yomu_domain/yomu_domain.dart';
import 'package:yomu_local_archive/yomu_local_archive.dart';
import 'package:yomu_reader/yomu_reader.dart';

/// 解析单页有效像素尺寸：优先页面元数据，其次已解码/嗅探尺寸，最后回退兜底值；
/// 开启去白边且已知有效裁剪区时，同步换算为裁后可见内容尺寸。
({int width, int height}) resolvePageDimensions(
  PageInfo info, {
  ui.Image? decodedImage,
  ({int width, int height})? measured,
  BorderCrop? crop,
}) {
  final raw = _resolveRawPageDimensions(
    info,
    decodedImage: decodedImage,
    measured: measured,
  );
  if (crop == null || crop.isEmpty || crop.width <= 0 || crop.height <= 0) {
    return raw;
  }
  return (
    width: (raw.width * crop.width).round().clamp(1, raw.width),
    height: (raw.height * crop.height).round().clamp(1, raw.height),
  );
}

({int width, int height}) _resolveRawPageDimensions(
  PageInfo info, {
  ui.Image? decodedImage,
  ({int width, int height})? measured,
}) {
  final w = info.width;
  final h = info.height;
  if (w != null && w > 0 && h != null && h > 0) {
    return (width: w, height: h);
  }
  if (decodedImage != null &&
      decodedImage.width > 0 &&
      decodedImage.height > 0) {
    return (width: decodedImage.width, height: decodedImage.height);
  }
  if (measured != null && measured.width > 0 && measured.height > 0) {
    return measured;
  }
  return (
    width: (w != null && w > 0) ? w : kFallbackPageWidth,
    height: (h != null && h > 0) ? h : kFallbackPageHeight,
  );
}

/// 按书籍生命周期缓存运行时嗅探到的页宽高与去白边裁剪区。
final class ReaderPageMetricsCache {
  final Map<int, ({int width, int height})> _measuredSizes =
      <int, ({int width, int height})>{};
  final Map<int, BorderCrop> _pageCrops = <int, BorderCrop>{};

  void clear() {
    _measuredSizes.clear();
    _pageCrops.clear();
  }

  ({int width, int height}) dimensionsFor(
    int index,
    PageInfo info, {
    ui.Image? decodedImage,
    required bool trimBorders,
  }) => resolvePageDimensions(
    info,
    decodedImage: decodedImage,
    measured: _measuredSizes[index],
    crop: trimBorders ? _pageCrops[index] : null,
  );

  void probe({
    required BuildContext context,
    required WidgetRef ref,
    required String bookId,
    required List<PageInfo> pages,
    required Iterable<int> indices,
    required bool trimBorders,
  }) => probePageMetrics(
    context: context,
    ref: ref,
    bookId: bookId,
    pages: pages,
    indices: indices,
    trimBorders: trimBorders,
    sizeCache: _measuredSizes,
    cropCache: _pageCrops,
  );
}

/// 同步当前跨页缺失的原始宽高（字节头部嗅探）与去白边裁剪区。
void probePageMetrics({
  required BuildContext context,
  required WidgetRef ref,
  required String bookId,
  required List<PageInfo> pages,
  required Iterable<int> indices,
  required bool trimBorders,
  required Map<int, ({int width, int height})> sizeCache,
  required Map<int, BorderCrop> cropCache,
}) {
  String? sourceKey;
  String resolveSourceKey() => sourceKey ??=
      ScopedSourceScope.maybeOf(context) ??
      ref.watch(activeSourceProvider).sourceKey;

  for (final index in indices) {
    if (index < 0 || index >= pages.length) continue;
    final page = index + 1;
    final info = pages[index];
    if (!sizeCache.containsKey(index) &&
        ((info.width ?? 0) <= 0 || (info.height ?? 0) <= 0)) {
      final key = resolveSourceKey();
      final bytes =
          ref
              .watch(
                readerPageImageProvider((
                  sourceKey: key,
                  bookId: bookId,
                  page: page,
                )),
              )
              .value ??
          ref
              .read(readerRepositoryForSourceProvider(key))
              .cachedPageImage(bookId, page);
      if (bytes != null) {
        final dims = sniffImageDimensions(bytes);
        if (dims != null && dims.width > 0 && dims.height > 0) {
          sizeCache[index] = dims;
        }
      }
    }
    if (trimBorders && !cropCache.containsKey(index)) {
      final key = resolveSourceKey();
      final crop = ref
          .watch(
            pageBorderCropProvider((
              sourceKey: key,
              bookId: bookId,
              page: page,
            )),
          )
          .value;
      if (crop != null) cropCache[index] = crop;
    }
  }
}
