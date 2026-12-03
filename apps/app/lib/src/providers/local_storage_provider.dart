import 'dart:io';

import 'package:flutter/services.dart' show MissingPluginException;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:yomu/src/data/local/local_storage_breakdown.dart';
import 'package:yomu/src/data/logging/app_logger.dart';
import 'package:yomu/src/providers/cache_providers.dart';
import 'package:yomu/src/providers/local_import_provider.dart';
import 'package:yomu/src/providers/source_registry_provider.dart';

export 'package:yomu/src/data/local/local_storage_breakdown.dart';
export 'package:yomu/src/providers/source_registry_provider.dart'
    show localStorageInspectorProvider;

/// 供 UI 派发的「清空被动浏览缓存与远程非 Range 归档暂存区」单步动作。
final Provider<Future<void> Function()> clearOfflineCacheActionProvider =
    Provider<Future<void> Function()>((Ref ref) {
      return () async {
        await ref.read(httpCacheProvider).clear();
        try {
          await ref.read(remoteStagingCacheProvider).clearAll();
        } on MissingPluginException catch (error) {
          AppLogger.instance.debug(
            'OfflineCache',
            'remote staging clear skipped without platform plugin',
            error: error,
          );
        } on FileSystemException catch (error) {
          AppLogger.instance.warning(
            'OfflineCache',
            'remote staging clear skipped on filesystem error',
            error: error,
          );
        }
        ref.invalidate(cacheUsageProvider);
        ref.invalidate(localStorageBreakdownProvider);
      };
    });

/// 本地书库拆分后的机内真实占用与外部原位挂载统计（编目变更自动刷新）。
final FutureProvider<LocalStorageBreakdown> localStorageBreakdownProvider =
    FutureProvider<LocalStorageBreakdown>((Ref ref) async {
      final inspector = ref.watch(localStorageInspectorProvider);
      final sub = inspector.watchCatalogUpdates().listen(
        (_) => ref.invalidateSelf(),
      );
      ref.onDispose(sub.cancel);
      return inspector.inspect();
    });

/// 一键清理自动生成的封面缩略图，并刷新本地存储统计与书架封面。
Future<CoverCleanupResult> clearLocalCoverThumbnails(WidgetRef ref) async {
  final result = await ref
      .read(localStorageInspectorProvider)
      .clearCoverThumbnails();
  ref.invalidate(localStorageBreakdownProvider);
  ref.invalidate(localStorageUsageProvider);
  return result;
}

/// 一键清理历史非必要页表并执行 SQLite 增量空间回收。
Future<DatabaseCompactResult> compactLocalDatabases(WidgetRef ref) async {
  final result = await ref
      .read(localStorageInspectorProvider)
      .compactDatabases(cacheDb: ref.read(httpCacheDatabaseProvider));
  ref.invalidate(localStorageBreakdownProvider);
  ref.invalidate(cacheUsageProvider);
  return result;
}
