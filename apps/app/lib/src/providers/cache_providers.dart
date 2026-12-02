import 'dart:io';

import 'package:drift/drift.dart';
import 'package:drift/native.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart' show MissingPluginException;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:yomu/src/data/cache/drift_http_cache.dart';
import 'package:yomu/src/data/cache/http_cache_database.dart';
import 'package:yomu/src/data/download/downloads_store.dart';
import 'package:yomu/src/data/remote_mount/remote_page_disk_cache.dart';
import 'package:yomu/src/data/remote_mount/remote_staging_cache.dart';
import 'package:yomu/src/data/sqlite_maintenance.dart';
import 'package:yomu/src/session/session_controller.dart';
import 'package:path_provider/path_provider.dart';

export 'package:yomu/src/data/cache/http_cache_database.dart'
    show HttpCacheDownloadsDao;

/// 内容缓存库（Drift，独立于进度库）。
final Provider<HttpCacheDatabase> httpCacheDatabaseProvider =
    Provider<HttpCacheDatabase>((Ref ref) {
      final serverStore = ref.read(serverStoreProvider);
      final db = HttpCacheDatabase(
        _openCacheConnection(),
        defaultLegacyScope: () async {
          final saved = await serverStore.load();
          return saved?.address.baseUrl ?? '';
        },
      );
      ref.onDispose(db.close);
      return db;
    });

LazyDatabase _openCacheConnection() {
  return LazyDatabase(() async {
    try {
      final dir = await getApplicationSupportDirectory();
      final file = File('${dir.path}/komga_cache.sqlite');
      return NativeDatabase.createInBackground(
        file,
        setup: (rawDb) {
          rawDb.execute('PRAGMA busy_timeout = $kSqliteBusyTimeoutMs');
        },
      );
    } on MissingPluginException {
      return NativeDatabase.memory();
    } on FlutterError {
      return NativeDatabase.memory();
    }
  });
}

/// 会话与 UI 共用的缓存实例（同一个 [DriftHttpCache.offline] 通知源）。
final Provider<DriftHttpCache> httpCacheProvider = Provider<DriftHttpCache>((
  Ref ref,
) {
  final cache = DriftHttpCache(ref.watch(httpCacheDatabaseProvider));
  ref.onDispose(cache.dispose);
  return cache;
});

/// 离线下载记录与队列持久化仓储（组合根装配，屏蔽底层 `HttpCacheDatabase`）。
final Provider<DownloadsStore> downloadsStoreProvider =
    Provider<DownloadsStore>(
      (Ref ref) => DownloadsStore(ref.watch(httpCacheDatabaseProvider)),
    );

/// 远程挂载书籍页图可再生磁盘缓存（复用 `komga_cache.sqlite` 的 256 MB LRU 预算与清理入口）。
final Provider<RemotePageDiskCache> remotePageDiskCacheProvider =
    Provider<RemotePageDiskCache>(
      (Ref ref) =>
          DriftRemotePageDiskCache(ref.watch(httpCacheDatabaseProvider)),
    );

/// 远程 PDF / CBR / CB7 按需流式暂存缓存（512 MB LRU 上限，卸载挂载根时同步清理）。
final Provider<RemoteStagingCache> remoteStagingCacheProvider =
    Provider<RemoteStagingCache>((Ref _) => RemoteStagingCache());

/// 缓存占用（设置页，ARC-10 监听 Drift 表更新流自动刷新，并合并远程非 Range 归档暂存区）。
final cacheUsageProvider = FutureProvider<CacheUsage>((Ref ref) async {
  final cache = ref.watch(httpCacheProvider);
  final stagingCache = ref.watch(remoteStagingCacheProvider);
  final sub = cache.updates.listen((_) => ref.invalidateSelf());
  ref.onDispose(sub.cancel);
  final httpUsage = await cache.usage();
  try {
    final staging = await stagingCache.inspectUsage();
    return CacheUsage(
      bytes: httpUsage.bytes + staging.totalBytes,
      entries: httpUsage.entries + staging.fileCount,
    );
  } on MissingPluginException {
    // 测试/无原生路径插件环境下忽略暂存目录统计，保留 SQLite 缓存统计。
    return httpUsage;
  } on FileSystemException {
    return httpUsage;
  }
});

/// 当前是否处于"离线（或服务端不可用）"状态。
///
/// 用 [DriftHttpCache.offline] 的 `ValueListenable` 而不是 Riverpod 状态：
/// 状态由传输层写、UI 只读，中间不需要一个可变的 provider 来转发。
final Provider<ValueListenable<bool>> offlineProvider =
    Provider<ValueListenable<bool>>((Ref ref) {
      return ref.watch(httpCacheProvider).offline;
    });
