import 'dart:io';

import 'package:drift/drift.dart';
import 'package:flutter/services.dart' show MissingPluginException;
import 'package:path_provider/path_provider.dart';
import 'package:yomu/src/data/cache/http_cache_database.dart';
import 'package:yomu/src/data/local/local_catalog_database.dart';
import 'package:yomu/src/data/local/local_catalog_write_dao.dart';
import 'package:yomu/src/data/local/local_comics_storage.dart';
import 'package:yomu/src/data/progress/progress_database.dart';
import 'package:yomu/src/data/remote_mount/remote_staging_cache.dart';
import 'package:yomu/src/data/sqlite_maintenance.dart';

/// 友好的存储字节数格式化（B / KB / MB / GB）。
String formatStorageBytes(int bytes) {
  if (bytes <= 0) return '0 B';
  if (bytes < 1024) return '$bytes B';
  if (bytes < 1024 * 1024) return '${(bytes / 1024).toStringAsFixed(0)} KB';
  if (bytes < 1024 * 1024 * 1024) {
    return '${(bytes / (1024 * 1024)).toStringAsFixed(1)} MB';
  }
  return '${(bytes / (1024 * 1024 * 1024)).toStringAsFixed(2)} GB';
}

/// 本地书库机内真实占用与外部原位挂载的拆分快照。
final class LocalStorageBreakdown {
  const LocalStorageBreakdown({
    this.managedBooksCount = 0,
    this.managedBooksBytes = 0,
    this.externalBooksCount = 0,
    this.externalBooksBytes = 0,
    this.coverThumbsCount = 0,
    this.coverThumbsBytes = 0,
    this.databaseBytes = 0,
    this.stagingFilesCount = 0,
    this.stagingBytes = 0,
  });

  static const LocalStorageBreakdown empty = LocalStorageBreakdown();

  /// 复制到应用受管沙盒的本地漫画（真正占机内存储）。
  final int managedBooksCount;
  final int managedBooksBytes;

  /// 原位挂载的外部/网盘漫画（不复制本体到机内，仅作索引展示）。
  final int externalBooksCount;
  final int externalBooksBytes;

  /// 自动生成的封面缩略图缓存（`<ApplicationSupport>/local_comics/covers/`）。
  final int coverThumbsCount;
  final int coverThumbsBytes;

  /// 本地用户与索引数据库真实磁盘大小（`komga_native.sqlite` 含 WAL/SHM）。
  final int databaseBytes;

  /// 远程非 Range 归档（PDF / CBR / CB7）暂存区占用。
  final int stagingFilesCount;
  final int stagingBytes;

  /// 本地书库在机内存储的真实总占用（不含零拷贝外部挂载文件本体）。
  int get internalTotalBytes =>
      managedBooksBytes + coverThumbsBytes + databaseBytes;

  int get totalCatalogBooksCount => managedBooksCount + externalBooksCount;
}

/// 清理封面缩略图的结果摘要。
final class CoverCleanupResult {
  const CoverCleanupResult({
    required this.removedFiles,
    required this.reclaimedBytes,
  });

  final int removedFiles;
  final int reclaimedBytes;
}

/// 整理数据库空间的结果摘要。
final class DatabaseCompactResult {
  const DatabaseCompactResult({
    required this.prunedPageRows,
    required this.reclaimedBytes,
  });

  final int prunedPageRows;
  final int reclaimedBytes;
}

/// [LocalCatalogDatabase] 的冗余页表清理与按受管/外部拆分的轻量查询扩展。
extension LocalStorageDao on LocalCatalogDatabase {
  /// 分别统计受管沙盒书与外部原位挂载书的册数和标称体积。
  Future<
    ({int managedCount, int managedBytes, int externalCount, int externalBytes})
  >
  localBooksStorageSplit() async {
    final rows = await select(localBooksRows).get();
    var managedCount = 0;
    var managedBytes = 0;
    var externalCount = 0;
    var externalBytes = 0;
    for (final row in rows) {
      if (row.mountRootId == null) {
        managedCount++;
        managedBytes += row.sizeBytes;
      } else {
        externalCount++;
        externalBytes += row.sizeBytes;
      }
    }
    return (
      managedCount: managedCount,
      managedBytes: managedBytes,
      externalCount: externalCount,
      externalBytes: externalBytes,
    );
  }

  /// 清理历史版本遗留的非必要逐页索引行（仅保留超长切分 PDF 与 SAF/远程散图目录页表）。
  ///
  /// 清理不影响 `local_books_rows.pagesCount`，被清理的书籍打开阅读时自动按需解析页表。
  Future<int> pruneRedundantLocalPages() {
    return customUpdate(
      '''
      DELETE FROM local_pages_rows
      WHERE book_id NOT IN (
        SELECT DISTINCT book_id FROM local_pages_rows
        WHERE entry_name LIKE '%#slice=%'
      )
      AND book_id NOT IN (
        SELECT DISTINCT p.book_id
        FROM local_pages_rows p
        INNER JOIN local_books_rows b ON b.id = p.book_id
        WHERE b.storage_kind IN ('ext_folder', 'remote_folder')
          AND p.page_number = 1
          AND p.entry_name LIKE '%://%'
      )
      ''',
      updates: <TableInfo<Table, Object?>>{localPagesRows},
      updateKind: UpdateKind.delete,
    );
  }

  /// 清除所有书籍的自动缩略图路径引用，但保留仍被自定义系列封面引用的路径。
  Future<Set<String>> clearGeneratedBookCoverRefs() async {
    final seriesRows = await select(localSeriesRows).get();
    final protectedPaths = <String>{
      for (final s in seriesRows)
        if (s.customCoverPath != null && s.customCoverPath!.isNotEmpty)
          s.customCoverPath!.replaceAll(r'\', '/'),
    };
    await update(localBooksRows).write(
      const LocalBooksRowsCompanion(coverThumbPath: Value<String?>(null)),
    );
    return protectedPaths;
  }
}

/// 本地书库磁盘占用巡检与维护服务（精准拆分机内真实占用，并提供安全清理入口）。
class LocalStorageInspector {
  LocalStorageInspector({
    required LocalCatalogDatabase db,
    ProgressDatabase? progressDb,
    required LocalComicsStorage storage,
    RemoteStagingCache? stagingCache,
    Future<File?> Function()? catalogDbFileResolver,
    Future<File?> Function()? progressDbFileResolver,
  }) : _db = db,
       _progressDb = progressDb,
       _storage = storage,
       _stagingCache = stagingCache,
       _catalogDbFileResolver = catalogDbFileResolver ?? _defaultCatalogDbFile,
       _progressDbFileResolver =
           progressDbFileResolver ?? _defaultProgressDbFile;

  final LocalCatalogDatabase _db;
  final ProgressDatabase? _progressDb;
  final LocalComicsStorage _storage;
  final RemoteStagingCache? _stagingCache;
  final Future<File?> Function() _catalogDbFileResolver;
  final Future<File?> Function() _progressDbFileResolver;

  /// 订阅本地编目表变更流（供 Provider 自动刷新空间统计，彻底屏蔽底层 Drift 类型）。
  Stream<void> watchCatalogUpdates() => _db.localCatalogUpdates().map((_) {});

  static Future<File?> _defaultCatalogDbFile() async {
    try {
      final dir = await getApplicationSupportDirectory();
      return File('${dir.path}/local_catalog.sqlite');
    } on Exception {
      return null;
    }
  }

  static Future<File?> _defaultProgressDbFile() async {
    try {
      final dir = await getApplicationSupportDirectory();
      return File('${dir.path}/komga_native.sqlite');
    } on Exception {
      return null;
    }
  }

  /// 巡检本机受管书、外部挂载书、封面缩略图目录、索引数据库与远程暂存区的真实占用。
  Future<LocalStorageBreakdown> inspect() async {
    final split = await _db.localBooksStorageSplit();
    final covers = await _inspectCoversDirectory();
    final catalogDbFile = await _catalogDbFileResolver();
    final progressDbFile = await _progressDbFileResolver();
    final catalogBytes = catalogDbFile == null
        ? 0
        : await sqliteFilesTotalBytes(catalogDbFile);
    final progressBytes = progressDbFile == null
        ? 0
        : await sqliteFilesTotalBytes(progressDbFile);
    final staging = await _inspectStaging();

    return LocalStorageBreakdown(
      managedBooksCount: split.managedCount,
      managedBooksBytes: split.managedBytes,
      externalBooksCount: split.externalCount,
      externalBooksBytes: split.externalBytes,
      coverThumbsCount: covers.count,
      coverThumbsBytes: covers.bytes,
      databaseBytes: catalogBytes + progressBytes,
      stagingFilesCount: staging.fileCount,
      stagingBytes: staging.totalBytes,
    );
  }

  /// 清理所有可再生的自动封面缩略图与孤儿文件（严格保留用户手动设置/侧车的系列自定义封面）。
  Future<CoverCleanupResult> clearCoverThumbnails() async {
    final protectedPaths = await _db.clearGeneratedBookCoverRefs();
    final root = await _storage.rootDirectory();
    final coversDir = Directory('${root.path}/covers');
    if (!await coversDir.exists()) {
      return const CoverCleanupResult(removedFiles: 0, reclaimedBytes: 0);
    }

    var removedFiles = 0;
    var reclaimedBytes = 0;
    await for (final entity in coversDir.list(followLinks: false)) {
      if (entity is! File) continue;
      final name = entity.path.replaceAll(r'\', '/').split('/').last;
      final relPath = 'covers/$name';
      if (protectedPaths.contains(relPath)) continue;
      try {
        final len = await entity.length();
        await entity.delete();
        removedFiles++;
        reclaimedBytes += len;
      } on FileSystemException {
        // 忽略单个占用文件清理失败。
      }
    }
    return CoverCleanupResult(
      removedFiles: removedFiles,
      reclaimedBytes: reclaimedBytes,
    );
  }

  /// 清理历史非必要页表并执行 SQLite 增量空间回收（含用户库与可选缓存库整理）。
  Future<DatabaseCompactResult> compactDatabases({
    HttpCacheDatabase? cacheDb,
  }) async {
    final pruned = await _db.pruneRedundantLocalPages();
    final savedCatalog = await _db.compactStorage();
    final savedProgress = _progressDb == null
        ? 0
        : await _progressDb.compactStorage();
    final savedCache = cacheDb == null ? 0 : await cacheDb.compactStorage();
    return DatabaseCompactResult(
      prunedPageRows: pruned,
      reclaimedBytes: savedCatalog + savedProgress + savedCache,
    );
  }

  Future<({int count, int bytes})> _inspectCoversDirectory() async {
    final Directory root;
    try {
      root = await _storage.rootDirectory();
    } on MissingPluginException {
      return (count: 0, bytes: 0);
    } on FileSystemException {
      return (count: 0, bytes: 0);
    }
    final coversDir = Directory('${root.path}/covers');
    if (!await coversDir.exists()) return (count: 0, bytes: 0);
    var count = 0;
    var bytes = 0;
    await for (final entity in coversDir.list(followLinks: false)) {
      if (entity is! File) continue;
      try {
        bytes += await entity.length();
        count++;
      } on FileSystemException {
        // 忽略并发清理中的文件。
      }
    }
    return (count: count, bytes: bytes);
  }

  Future<({int fileCount, int totalBytes})> _inspectStaging() async {
    final cache = _stagingCache;
    if (cache == null) return (fileCount: 0, totalBytes: 0);
    try {
      return await cache.inspectUsage();
    } on MissingPluginException {
      return (fileCount: 0, totalBytes: 0);
    } on FileSystemException {
      return (fileCount: 0, totalBytes: 0);
    }
  }
}
