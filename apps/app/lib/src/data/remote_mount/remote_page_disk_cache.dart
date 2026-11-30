import 'dart:typed_data';

import 'package:yomu/src/data/cache/http_cache_database.dart';

/// 远程挂载目录（WebDAV / SMB）书籍的本地可再生页图磁盘缓存抽象（ADR 0012）。
///
/// 复用 `komga_cache.sqlite` 的 256 MB 被动浏览 LRU 预算与设置页清理入口，
/// 让翻回上一页与二次打开章节零网络等待，且在断网时可离线回看已缓存页面。
abstract interface class RemotePageDiskCache {
  Future<Uint8List?> read(String rootId, String bookId, int page);

  Future<void> write(String rootId, String bookId, int page, Uint8List bytes);

  Future<void> clearRoot(String rootId);
}

/// 基于 [HttpCacheDatabase] 的生产实现（按 `remote_mount:<rootId>` 分区隔离）。
final class DriftRemotePageDiskCache implements RemotePageDiskCache {
  DriftRemotePageDiskCache(this._db);

  final HttpCacheDatabase _db;

  static String scopeForRoot(String rootId) => 'remote_mount:$rootId';

  static String keyForPage(String bookId, int page) =>
      'book://$bookId/page/$page';

  @override
  Future<Uint8List?> read(String rootId, String bookId, int page) async {
    final row = await _db.read(scopeForRoot(rootId), keyForPage(bookId, page));
    return row?.body;
  }

  @override
  Future<void> write(String rootId, String bookId, int page, Uint8List bytes) {
    if (bytes.isEmpty) return Future<void>.value();
    return _db.write(
      scopeForRoot(rootId),
      keyForPage(bookId, page),
      'image',
      bytes,
    );
  }

  @override
  Future<void> clearRoot(String rootId) =>
      _db.clear(scope: scopeForRoot(rootId));
}

/// 无磁盘依赖的内存实现（供单测使用）。
final class InMemoryRemotePageDiskCache implements RemotePageDiskCache {
  final Map<String, Map<String, Uint8List>> _store =
      <String, Map<String, Uint8List>>{};

  @override
  Future<Uint8List?> read(String rootId, String bookId, int page) async =>
      _store[rootId]?['$bookId#$page'];

  @override
  Future<void> write(
    String rootId,
    String bookId,
    int page,
    Uint8List bytes,
  ) async {
    _store.putIfAbsent(rootId, () => <String, Uint8List>{})['$bookId#$page'] =
        bytes;
  }

  @override
  Future<void> clearRoot(String rootId) async {
    _store.remove(rootId);
  }
}
