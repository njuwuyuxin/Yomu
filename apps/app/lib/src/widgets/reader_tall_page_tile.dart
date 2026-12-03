import 'dart:async';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:yomu/src/data/tall_image_slice_cache.dart';
import 'package:yomu/src/providers/active_source_provider.dart';
import 'package:yomu/src/providers/reader_providers.dart';
import 'package:yomu/src/providers/source_scoped_providers.dart';
import 'package:yomu/src/widgets/reader_chrome.dart';
import 'package:yomu/src/widgets/reader_palette.dart';
import 'package:yomu/src/widgets/scoped_source_scope.dart';
import 'package:yomu_reader/yomu_reader.dart';

export 'package:yomu/src/data/tall_image_slice_cache.dart';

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
