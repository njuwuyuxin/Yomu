import 'dart:async';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:material_ui/material_ui.dart';
import 'package:yomu/src/widgets/page_curl.dart';

/// 卷页位图预解码与 `ImageCache` 同步借用器（独立黑盒协作者，零动画状态机耦合）。
///
/// 负责把已命中内存缓存的页字节同步借入 [CurlSheets]，并在帧尾异步预解码当前屏、
/// 相邻屏与翻页进行中的关键页位图，确保卷页起手首帧无闪烁。
final class ReaderCurlSheetLoader {
  ReaderCurlSheetLoader({
    required this.lookupCachedPageBytes,
    required this.loadPageBytes,
    required ValueChanged<int> onImageReady,
  }) : _sheets = CurlSheets(onImageReady: onImageReady);

  final Uint8List? Function(int pageIndex) lookupCachedPageBytes;
  final Future<Uint8List?> Function(String bookId, int pageIndex) loadPageBytes;

  final CurlSheets _sheets;
  bool _disposed = false;
  bool _scheduled = false;

  CurlSheets get sheets => _sheets;

  ui.Image? imageFor(int pageIndex) => _sheets.imageFor(pageIndex);

  void clear() => _sheets.clear();

  void protect(Set<int> pages) => _sheets.protect(pages);

  /// 同步查询已解码位图；若尚未入池但页字节已在内存缓存，尝试从 `ImageCache` 同步借用。
  ui.Image? imageOrAdoptSync(int pageIndex) {
    final existing = _sheets.imageFor(pageIndex);
    if (existing != null) return existing;
    final bytes = lookupCachedPageBytes(pageIndex);
    if (bytes == null) return null;
    final adopted = trySyncImageFromCache(bytes);
    if (adopted != null) _sheets.putSync(pageIndex, adopted);
    return _sheets.imageFor(pageIndex);
  }

  /// 在帧末合并调度并发预解码任务（同帧多次触发自动去重）。
  void schedule({
    required String bookId,
    required PageTurnEffect effect,
    required Set<int> Function() collectPages,
    required Set<int> Function() pinnedPages,
    required bool Function() isWanted,
  }) {
    if (effect != PageTurnEffect.curl || _scheduled) return;
    _scheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _scheduled = false;
      if (_disposed || !isWanted()) return;
      final pinned = pinnedPages();
      final pages = <int>{...collectPages(), ...pinned};
      unawaited(
        _sheets.ensure(
          pages: pages,
          pinned: pinned,
          decode: (int pageIndex) => _decodePage(
            bookId: bookId,
            pageIndex: pageIndex,
            isStillCurrent: isWanted,
          ),
          stillWanted: () => !_disposed && isWanted(),
        ),
      );
    });
  }

  Future<ui.Image?> _decodePage({
    required String bookId,
    required int pageIndex,
    required bool Function() isStillCurrent,
  }) async {
    final cached = lookupCachedPageBytes(pageIndex);
    final Uint8List resolvedBytes;
    if (cached != null) {
      final sync = trySyncImageFromCache(cached);
      if (sync != null) return sync;
      resolvedBytes = cached;
    } else {
      final loaded = await loadPageBytes(bookId, pageIndex);
      if (loaded == null) return null;
      resolvedBytes = loaded;
    }
    if (_disposed || !isStillCurrent()) return null;
    return decodeThroughImageCache(
      resolvedBytes,
      onRegisterCancel: (VoidCallback cancel) =>
          _sheets.registerCancel(pageIndex, cancel),
    );
  }

  void dispose() {
    _disposed = true;
    _sheets.dispose();
  }
}
