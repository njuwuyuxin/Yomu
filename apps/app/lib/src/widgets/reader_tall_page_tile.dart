import 'dart:async';
import 'dart:collection';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:yomu/src/providers/active_source_provider.dart';
import 'package:yomu/src/providers/reader_providers.dart';
import 'package:yomu/src/providers/source_scoped_providers.dart';
import 'package:yomu/src/widgets/reader_chrome.dart';
import 'package:yomu/src/widgets/reader_palette.dart';
import 'package:yomu/src/widgets/scoped_source_scope.dart';
import 'package:yomu_reader/yomu_reader.dart';

/// [TallImageSliceCache.acquire] 的结果：区分"图片解码失败"与"因淘汰/释放未取到句柄"。
final class TallTileAcquireResult {
  const TallTileAcquireResult({this.image, this.decodeFailed = false});

  /// 调用方独立持有的 `ui.Image` 克隆句柄；使用完毕或替换时必须由调用方 `dispose()`。
  final ui.Image? image;

  /// 为 `true` 表示底层解码明确失败（如图片字节损坏），调用方应对同一字节停止无限重试。
  final bool decodeFailed;
}

/// 超高条漫长图（> 4096px）的分片 `ui.Image` 缓存与生命周期管理（LMB-02）。
///
/// 解码后立即按 [TallImageTile] 切为多张高度 ≤ 2048px 的独立子纹理，
/// 并立刻释放临时整图，避免超出 GPU `GL_MAX_TEXTURE_SIZE` 黑屏或整图常驻 OOM。
///
/// 所有权约定：[peek] 与 [acquire] 始终返回 `ui.Image.clone()` 独立句柄，
/// 缓存 LRU 淘汰释放内部句柄时不会使仍在屏幕或预加载区渲染中的 `RawImage` 悬垂崩溃；
/// 调用方须在 State 替换或 `dispose()` 时释放自己持有的句柄。
final class TallImageSliceCache {
  TallImageSliceCache({this.maxCachedPages = 4}) : assert(maxCachedPages >= 1);

  final int maxCachedPages;
  final LinkedHashMap<int, List<ui.Image>> _pages =
      LinkedHashMap<int, List<ui.Image>>();
  final Map<int, Future<bool>> _inFlight = <int, Future<bool>>{};
  bool _disposed = false;

  @visibleForTesting
  int get cachedPageCount => _pages.length;

  @visibleForTesting
  bool containsPage(int pageIndex) => _pages.containsKey(pageIndex);

  /// 刷新指定页的 LRU 顺序（不影响图像引用计数）。
  void touch(int pageIndex) {
    final list = _pages.remove(pageIndex);
    if (list != null) {
      _pages[pageIndex] = list;
    }
  }

  /// 同步查询某页某个切片是否已就绪；命中时刷新 LRU 并返回调用方独立的 `clone()` 句柄。
  ui.Image? peek(int pageIndex, int tileIndex) {
    if (_disposed) return null;
    final list = _pages.remove(pageIndex);
    if (list == null) return null;
    _pages[pageIndex] = list;
    if (tileIndex < 0 || tileIndex >= list.length) return null;
    return list[tileIndex].clone();
  }

  /// 获取某页某个切片位图（同一页的多个切片并发请求会合并为一次解码切分）。
  Future<TallTileAcquireResult> acquire({
    required int pageIndex,
    required Uint8List bytes,
    required List<TallImageTile> tiles,
    required int tileIndex,
    required int targetDecodeWidth,
  }) async {
    if (_disposed || tiles.isEmpty) {
      return const TallTileAcquireResult();
    }
    final hit = peek(pageIndex, tileIndex);
    if (hit != null) {
      return TallTileAcquireResult(image: hit);
    }

    final pending = _inFlight.putIfAbsent(
      pageIndex,
      () => _decodeAndCache(
        pageIndex: pageIndex,
        bytes: bytes,
        tiles: tiles,
        targetDecodeWidth: targetDecodeWidth,
      ),
    );
    final decodeOk = await pending;
    if (_disposed) {
      return const TallTileAcquireResult();
    }
    if (!decodeOk) {
      return const TallTileAcquireResult(decodeFailed: true);
    }
    return TallTileAcquireResult(image: peek(pageIndex, tileIndex));
  }

  Future<bool> _decodeAndCache({
    required int pageIndex,
    required Uint8List bytes,
    required List<TallImageTile> tiles,
    required int targetDecodeWidth,
  }) async {
    try {
      final result = await _decodeAndSlice(
        bytes: bytes,
        tiles: tiles,
        targetDecodeWidth: targetDecodeWidth,
      );
      if (result == null) return false;
      if (_disposed) {
        for (final img in result) {
          img.dispose();
        }
        return false;
      }

      final existing = _pages.remove(pageIndex);
      if (existing != null && !identical(existing, result)) {
        for (final img in existing) {
          img.dispose();
        }
      }
      _pages[pageIndex] = result;
      _evictIfNeeded();
      return true;
    } finally {
      unawaited(_inFlight.remove(pageIndex));
    }
  }

  void _evictIfNeeded() {
    while (_pages.length > maxCachedPages) {
      final oldestKey = _pages.keys.first;
      final removed = _pages.remove(oldestKey);
      if (removed != null) {
        for (final img in removed) {
          img.dispose();
        }
      }
    }
  }

  void dispose() {
    _disposed = true;
    for (final list in _pages.values) {
      for (final img in list) {
        img.dispose();
      }
    }
    _pages.clear();
  }

  static Future<List<ui.Image>?> _decodeAndSlice({
    required Uint8List bytes,
    required List<TallImageTile> tiles,
    required int targetDecodeWidth,
  }) async {
    ui.ImmutableBuffer? buffer;
    ui.ImageDescriptor? descriptor;
    ui.Codec? codec;
    ui.Image? fullImage;
    final out = <ui.Image>[];
    try {
      buffer = await ui.ImmutableBuffer.fromUint8List(bytes);
      descriptor = await ui.ImageDescriptor.encoded(buffer);
      final rawW = descriptor.width;
      final rawH = descriptor.height;
      if (rawW <= 0 || rawH <= 0) return null;

      final safeW = targetDecodeWidth.clamp(1, 2048).clamp(1, rawW);
      try {
        codec = await descriptor.instantiateCodec(targetWidth: safeW);
        final frame = await codec.getNextFrame();
        fullImage = frame.image;
      } on Exception {
        codec?.dispose();
        codec = await descriptor.instantiateCodec(
          targetHeight: kTallImageTriggerHeight.clamp(1, rawH),
        );
        final frame = await codec.getNextFrame();
        fullImage = frame.image;
      }

      final decW = fullImage.width.toDouble();
      final decH = fullImage.height.toDouble();
      final paint = Paint()..filterQuality = FilterQuality.medium;

      for (final tile in tiles) {
        final srcTop = (tile.topFraction * decH).clamp(0.0, decH);
        final srcBottom = (tile.bottomFraction * decH).clamp(srcTop, decH);
        final sliceH = (srcBottom - srcTop).round().clamp(1, fullImage.height);
        final sliceW = fullImage.width.clamp(1, 2048);

        final recorder = ui.PictureRecorder();
        final canvas = Canvas(recorder);
        canvas.drawImageRect(
          fullImage,
          Rect.fromLTRB(0, srcTop, decW, srcBottom),
          Rect.fromLTWH(0, 0, sliceW.toDouble(), sliceH.toDouble()),
          paint,
        );
        final picture = recorder.endRecording();
        final sliceImg = await picture.toImage(sliceW, sliceH);
        picture.dispose();
        out.add(sliceImg);
      }
      return out;
    } on Exception {
      for (final img in out) {
        img.dispose();
      }
      return null;
    } finally {
      fullImage?.dispose();
      codec?.dispose();
      descriptor?.dispose();
      buffer?.dispose();
    }
  }
}

/// 渲染超高条漫长图中的单个纵向分片（LMB-02）。
class ReaderTallPageTile extends ConsumerStatefulWidget {
  const ReaderTallPageTile({
    required this.bookId,
    required this.pageIndex,
    required this.tile,
    required this.allTiles,
    required this.palette,
    required this.cache,
    required this.targetDecodeWidth,
    super.key,
  });

  final String bookId;
  final int pageIndex;
  final TallImageTile tile;
  final List<TallImageTile> allTiles;
  final ReaderPalette palette;
  final TallImageSliceCache cache;
  final int targetDecodeWidth;

  @override
  ConsumerState<ReaderTallPageTile> createState() => _ReaderTallPageTileState();
}

class _ReaderTallPageTileState extends ConsumerState<ReaderTallPageTile> {
  ui.Image? _image;
  Uint8List? _imageBytes;
  Uint8List? _inFlightBytes;
  Uint8List? _failedBytes;
  int _requestToken = 0;

  void _replaceImage(ui.Image? next, {Uint8List? bytes}) {
    if (identical(_image, next)) {
      _imageBytes = next == null ? null : bytes;
      return;
    }
    _image?.dispose();
    _image = next;
    _imageBytes = next == null ? null : bytes;
  }

  void _ensureTile(Uint8List bytes) {
    // 已经持有本批字节的有效切片句柄时，同步刷新缓存 LRU 即可。
    if (_image != null && identical(_imageBytes, bytes)) {
      widget.cache.touch(widget.pageIndex);
      return;
    }

    final syncHit = widget.cache.peek(widget.pageIndex, widget.tile.index);
    if (syncHit != null) {
      _replaceImage(syncHit, bytes: bytes);
      _inFlightBytes = null;
      _failedBytes = null;
      return;
    }

    // 仅在"同批字节仍在解码中"或"同批字节已明确解码失败"时跳过，
    // 避免缓存 LRU 淘汰后因 Uint8List 仍是同一实例而永久卡在空占位。
    if (identical(_inFlightBytes, bytes) || identical(_failedBytes, bytes)) {
      return;
    }

    _inFlightBytes = bytes;
    final token = ++_requestToken;
    unawaited(
      widget.cache
          .acquire(
            pageIndex: widget.pageIndex,
            bytes: bytes,
            tiles: widget.allTiles,
            tileIndex: widget.tile.index,
            targetDecodeWidth: widget.targetDecodeWidth,
          )
          .then((TallTileAcquireResult result) {
            if (identical(_inFlightBytes, bytes)) {
              _inFlightBytes = null;
            }
            if (!mounted || token != _requestToken) {
              result.image?.dispose();
              return;
            }
            final img = result.image;
            if (img == null) {
              if (result.decodeFailed) {
                _failedBytes = bytes;
              }
              return;
            }
            _failedBytes = null;
            setState(() => _replaceImage(img, bytes: bytes));
          }),
    );
  }

  @override
  void didUpdateWidget(ReaderTallPageTile oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.pageIndex != widget.pageIndex ||
        oldWidget.tile.index != widget.tile.index ||
        oldWidget.bookId != widget.bookId ||
        !identical(oldWidget.cache, widget.cache) ||
        oldWidget.targetDecodeWidth != widget.targetDecodeWidth ||
        oldWidget.allTiles.length != widget.allTiles.length) {
      _requestToken++;
      _inFlightBytes = null;
      _failedBytes = null;
      _replaceImage(null);
    }
  }

  @override
  void dispose() {
    _requestToken++;
    _replaceImage(null);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final page = widget.pageIndex + 1;
    final sourceKey =
        ScopedSourceScope.maybeOf(context) ??
        ref.watch(activeSourceProvider).sourceKey;
    final request = (sourceKey: sourceKey, bookId: widget.bookId, page: page);
    final repo = ref.watch(readerRepositoryForSourceProvider(sourceKey));
    final async = ref.watch(readerPageImageProvider(request));
    final bytes = async.value ?? repo.cachedPageImage(widget.bookId, page);
    final error = async.error;

    if (bytes != null) {
      _ensureTile(bytes);
      final img = _image;
      if (img != null) {
        return SizedBox.expand(
          key: Key('reader-tall-tile-${widget.pageIndex}-${widget.tile.index}'),
          child: RawImage(
            image: img,
            fit: BoxFit.fill,
            filterQuality: FilterQuality.medium,
          ),
        );
      }
      return SizedBox.expand(
        key: Key(
          'reader-tall-tile-loading-${widget.pageIndex}-${widget.tile.index}',
        ),
        child: widget.tile.index == 0
            ? Center(
                child: CircularProgressIndicator(
                  color: widget.palette.onBackgroundMuted,
                ),
              )
            : const SizedBox.shrink(),
      );
    }

    if (error != null) {
      if (widget.tile.index != 0) return const SizedBox.shrink();
      return Center(
        child: PageError(
          error: error,
          palette: widget.palette,
          onRetry: () => ref.invalidate(readerPageImageProvider(request)),
        ),
      );
    }

    if (widget.tile.index != 0) return const SizedBox.shrink();
    return Center(
      child: CircularProgressIndicator(
        key: Key('reader-page-loading-${widget.pageIndex}'),
        color: widget.palette.onBackgroundMuted,
      ),
    );
  }
}
