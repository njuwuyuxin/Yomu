import 'dart:async';
import 'dart:ui' as ui;

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:yomu/src/data/page_image_dimensions.dart';
import 'package:yomu/src/providers/reader_providers.dart';
import 'package:yomu/src/providers/source_scoped_providers.dart';
import 'package:yomu/src/widgets/reader_page.dart';
import 'package:yomu_domain/yomu_domain.dart';
import 'package:yomu_local_archive/yomu_local_archive.dart';
import 'package:yomu_reader/yomu_reader.dart';

/// 运行时测得单页像素宽高时的回调（[physicalIndex] 为 0 基物理页索引）。
typedef PageDimensionsCallback = void Function(
  int physicalIndex,
  int width,
  int height,
);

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
  final Set<int> _descriptorProbed = <int>{};

  void clear() {
    _measuredSizes.clear();
    _pageCrops.clear();
    _descriptorProbed.clear();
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
    required WidgetRef ref,
    required String sourceKey,
    required String bookId,
    required List<PageInfo> pages,
    required Iterable<int> indices,
    required bool trimBorders,
    PageDimensionsCallback? onMeasured,
  }) => probePageMetrics(
    ref: ref,
    sourceKey: sourceKey,
    bookId: bookId,
    pages: pages,
    indices: indices,
    trimBorders: trimBorders,
    sizeCache: _measuredSizes,
    cropCache: _pageCrops,
    descriptorProbed: _descriptorProbed,
    onMeasured: onMeasured,
  );
}

/// 同步当前跨页缺失的原始宽高（字节头部嗅探 + 原生编码器头回退）与去白边裁剪区。
void probePageMetrics({
  required WidgetRef ref,
  required String sourceKey,
  required String bookId,
  required List<PageInfo> pages,
  required Iterable<int> indices,
  required bool trimBorders,
  required Map<int, ({int width, int height})> sizeCache,
  required Map<int, BorderCrop> cropCache,
  Set<int>? descriptorProbed,
  PageDimensionsCallback? onMeasured,
}) {
  for (final index in indices) {
    if (index < 0 || index >= pages.length) continue;
    final page = index + 1;
    final info = pages[index];
    if ((info.width ?? 0) <= 0 || (info.height ?? 0) <= 0) {
      final cached = sizeCache[index];
      if (cached != null) {
        onMeasured?.call(index, cached.width, cached.height);
      } else {
        final bytes =
            ref
                .watch(
                  readerPageImageProvider((
                    sourceKey: sourceKey,
                    bookId: bookId,
                    page: page,
                  )),
                )
                .value ??
            ref
                .read(readerRepositoryForSourceProvider(sourceKey))
                .cachedPageImage(bookId, page);
        if (bytes != null) {
          final dims = sniffImageDimensions(bytes);
          if (dims != null && dims.width > 0 && dims.height > 0) {
            sizeCache[index] = dims;
            onMeasured?.call(index, dims.width, dims.height);
          } else if (descriptorProbed == null || descriptorProbed.add(index)) {
            unawaited(
              decodeImageDimensionsDescriptor(bytes)
                  .then((({int width, int height})? decoded) {
                    if (decoded == null) return;
                    sizeCache[index] = decoded;
                    onMeasured?.call(index, decoded.width, decoded.height);
                  }),
            );
          }
        }
      }
    }
    if (trimBorders && !cropCache.containsKey(index)) {
      final crop = ref
          .watch(
            pageBorderCropProvider((
              sourceKey: sourceKey,
              bookId: bookId,
              page: page,
            )),
          )
          .value;
      if (crop != null) cropCache[index] = crop;
    }
  }
}
