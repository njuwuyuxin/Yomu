import 'dart:async';
import 'dart:io';

import 'package:yomu/src/data/logging/app_logger.dart';
import 'package:yomu/src/data/logging/log_sanitizer.dart';
import 'package:yomu/src/data/local/archive_password_store.dart';
import 'package:yomu/src/data/local/cover_thumbnail_generator.dart';
import 'package:yomu/src/data/local/external_byte_source.dart';
import 'package:yomu/src/data/local/external_folder_scanner_helper.dart';
import 'package:yomu/src/data/local/external_roots_dao.dart';
import 'package:yomu/src/data/local/external_scan_indexer.dart';
import 'package:yomu/src/data/local/external_scan_log.dart';
import 'package:yomu/src/data/local/external_scan_password_pool.dart';
import 'package:yomu/src/data/local/external_scan_planner.dart';
import 'package:yomu/src/data/local/external_scan_run.dart';
import 'package:yomu/src/data/local/local_catalog_database.dart';
import 'package:yomu/src/data/local/local_catalog_delete_dao.dart';
import 'package:yomu/src/data/local/local_comic_importer_models.dart';
import 'package:yomu/src/data/local/local_comics_storage.dart';
import 'package:yomu/src/data/progress/progress_database.dart';
import 'package:yomu_platform/yomu_platform.dart';

export 'package:yomu/src/data/local/external_byte_source.dart'
    show
        ExternalScanFailure,
        ExternalScanProgress,
        ExternalScanSummary,
        ScanCancellationToken,
        maxScanFailureDetails,
        kIosFilesRootId;
export 'package:yomu/src/data/local/external_scan_log.dart'
    show ExternalScanEvent, ExternalScanEventKind;

/// 外部挂载目录增量扫描器（LMB-09 / ADR 0012）。
///
/// 按「安全枚举 → 纯差量规划（[planExternalRootScan]）→ 归档并发索引 → 散图目录索引
/// → 边车封面与缺失清理 → 统计落库」流水线编排，共用 [ExternalScanRun] 单调推进进度：
/// - 未变更文件直接跳过（零解包、零网络/磁盘 I/O）；
/// - 新增/修改文件原位索引（保留已有 `bookId` 不丢阅读进度与书签）；
/// - `listTree` 抛 [ExternalRootException]、枚举不完整或用户取消时，**绝不清理已有旧索引**；
/// - 远程挂载支持有界并发（默认 3）与逐本落库断点续扫。
final class ExternalDirectoryScanner {
  ExternalDirectoryScanner({
    required LocalCatalogDatabase db,
    ProgressDatabase? progressDb,
    required LocalComicsStorage storage,
    required ExternalRootsBridge bridge,
    NativePdfBridge? pdfBridge,
    NativeArchiveBridge? archiveBridge,
    ArchivePasswordStore? passwordStore,
    CoverThumbnailEncoder coverEncoder = encodeDefaultCoverThumbnail,
  }) : _db = db,
       _progressDb = progressDb,
       _storage = storage,
       _bridge = bridge,
       _pdfBridge = pdfBridge ?? ChannelNativePdfBridge(),
       _archiveBridge = archiveBridge,
       _passwordStore = passwordStore,
       _coverEncoder = coverEncoder;

  final LocalCatalogDatabase _db;
  final ProgressDatabase? _progressDb;
  final LocalComicsStorage _storage;
  final ExternalRootsBridge _bridge;
  final NativePdfBridge _pdfBridge;
  final NativeArchiveBridge? _archiveBridge;
  final ArchivePasswordStore? _passwordStore;
  final CoverThumbnailEncoder _coverEncoder;
  int _idSeq = 0;

  String _nextId(String prefix) {
    final micros = DateTime.now().microsecondsSinceEpoch;
    _idSeq = (_idSeq + 1) & 0xFFFF;
    return 'local:${prefix}_${micros}_$_idSeq';
  }

  /// iOS `Files.app` 目录自发现：确保应用 `Documents` 目录存在挂载根并增量扫描。
  Future<ExternalScanSummary> discoverAndScanDocumentsDirectory(
    Directory documentsDir, {
    String displayName = 'Files · Yomu',
    DateTime? nowOverride,
    void Function(ExternalScanProgress progress)? onProgress,
    void Function(ExternalScanEvent event)? onEvent,
    ScanCancellationToken? cancelToken,
  }) async {
    if (!await documentsDir.exists()) return const ExternalScanSummary();
    final root = MountedExternalRoot(
      id: kIosFilesRootId,
      displayName: displayName,
      uriOrBookmark: documentsDir.path,
      kind: ExternalRootKind.localDirectory,
      hasNomedia: true,
    );
    await _db.upsertMountedRoot(root, nowOverride: nowOverride);
    return scanRoot(
      root,
      nowOverride: nowOverride,
      onProgress: onProgress,
      onEvent: onEvent,
      cancelToken: cancelToken,
    );
  }

  /// 对单个已挂载外部目录执行增量扫描。
  Future<ExternalScanSummary> scanRoot(
    MountedExternalRoot root, {
    void Function(ExternalScanProgress progress)? onProgress,
    void Function(ExternalScanEvent event)? onEvent,
    ScanCancellationToken? cancelToken,
    int? concurrency,
    DateTime? nowOverride,
  }) async {
    if (cancelToken?.isCancelled == true) {
      return const ExternalScanSummary(cancelled: true);
    }
    final listing = await _listTree(root);
    if (cancelToken?.isCancelled == true) {
      return const ExternalScanSummary(cancelled: true);
    }

    final existingRows = await _db.booksForMountedRoot(root.id);
    await _guardUnexpectedEmptyListing(root, listing, existingRows);

    final existingRowByRel = <String, LocalBooksRow>{
      for (final row in existingRows)
        if (row.sourceRelativePath != null) row.sourceRelativePath!: row,
    };
    final plan = planExternalRootScan(
      entries: listing.entries,
      existingBooks: <ExternalBookFingerprint>[
        for (final row in existingRows) ExternalBookFingerprint.fromRow(row),
      ],
      isRemoteRoot: root.kind.isRemote,
    );
    final run = ExternalScanRun(
      root: root,
      totalCandidates: plan.totalCandidates,
      onProgress: onProgress,
      onEvent: onEvent,
    )..reportStart(plan.firstCandidateName);

    final passwordPool = ExternalScanPasswordPool.fromEntries(
      <ExternalTreeEntry>[for (final c in plan.archives) c.entry],
      commonPasswords:
          await _passwordStore?.loadCommonPasswords() ?? const <String>[],
    );

    await _runArchivePass(
      root: root,
      candidates: plan.archives,
      existingRowByRel: existingRowByRel,
      passwordPool: passwordPool,
      run: run,
      workerCount: (concurrency ?? (root.kind.isRemote ? 3 : 1)).clamp(1, 8),
      cancelToken: cancelToken,
      nowOverride: nowOverride,
    );

    await _runFolderPass(
      root: root,
      candidates: plan.folders,
      existingRowByRel: existingRowByRel,
      run: run,
      cancelToken: cancelToken,
      nowOverride: nowOverride,
    );

    final wasCancelled = cancelToken?.isCancelled == true;
    if (!wasCancelled) {
      await applyExternalSidecarCovers(
        db: _db,
        storage: _storage,
        bridge: _bridge,
        coverEncoder: _coverEncoder,
        root: root,
        allEntries: listing.entries,
        dirToSeriesIds: run.dirToSeriesIds,
      );

      // 枚举不完整或因深度上限截断时**绝不**清理：没出现在列表里的书可能只是没被读到。
      if (!listing.isTruncated) {
        await _removeMissingMountedBooks(
          existingRows: existingRows,
          seenRelPaths: plan.seenRelPaths,
          run: run,
        );
      }
    }

    final activeBooks = (await _db.booksForMountedRoot(root.id)).length;
    await _db.updateMountedRootScanStats(
      rootId: root.id,
      booksCount: activeBooks,
      scannedAt: nowOverride ?? DateTime.now(),
    );

    run.reportComplete(cancelled: wasCancelled);
    return run.buildSummary(
      cancelled: wasCancelled,
      incomplete: listing.isTruncated,
      unreadableDirs: listing.unreadableDirs,
    );
  }

  Future<ExternalTreeListing> _listTree(MountedExternalRoot root) async {
    final entries = await _bridge.listTree(root);
    final bridge = _bridge;
    final status = bridge is ExternalTreeListingBridge
        ? (bridge as ExternalTreeListingBridge).lastListingStatus(root)
        : const ExternalTreeListingStatus();
    return ExternalTreeListing(
      entries: entries,
      complete: status.complete,
      unreadableDirs: status.unreadableDirs,
      depthLimited: status.depthLimited,
    );
  }

  /// 目录"看起来空了"时先区分「用户删光」与「挂载掉线/权限被回收」，防止误清空索引。
  Future<void> _guardUnexpectedEmptyListing(
    MountedExternalRoot root,
    ExternalTreeListing listing,
    List<LocalBooksRow> existingRows,
  ) async {
    if (listing.entries.isNotEmpty || existingRows.isEmpty) return;
    if (listing.isTruncated) {
      throw const ExternalRootException(
        ExternalRootErrorKind.treeIncomplete,
        'Directory listing was incomplete; existing index preserved',
      );
    }
    final accessible = await _bridge.checkPermission(root);
    if (!accessible) {
      throw const ExternalRootException(
        ExternalRootErrorKind.permissionRevoked,
        'Directory is no longer accessible; existing index preserved',
      );
    }
  }

  Future<void> _runArchivePass({
    required MountedExternalRoot root,
    required List<PlannedArchiveCandidate> candidates,
    required Map<String, LocalBooksRow> existingRowByRel,
    required ExternalScanPasswordPool passwordPool,
    required ExternalScanRun run,
    required int workerCount,
    required ScanCancellationToken? cancelToken,
    required DateTime? nowOverride,
  }) async {
    var nextIndex = 0;

    Future<void> runWorker() async {
      while (true) {
        if (cancelToken?.isCancelled == true) return;
        if (nextIndex >= candidates.length) return;
        final candidate = candidates[nextIndex++];
        final entry = candidate.entry;
        final existing = existingRowByRel[entry.relativePath];

        if (candidate.unchanged && existing != null) {
          run.recordSkipped(
            dirKey: candidate.dirKey,
            seriesId: existing.seriesId,
            name: entry.name,
            relativePath: entry.relativePath,
            isCloudPlaceholder: entry.isCloudPlaceholder,
          );
        } else {
          final outcome = await scanExternalArchiveCandidate(
            db: _db,
            storage: _storage,
            bridge: _bridge,
            pdfBridge: _pdfBridge,
            archiveBridge: _archiveBridge,
            passwordStore: _passwordStore,
            passwordPool: passwordPool,
            dirKey: candidate.dirKey,
            coverEncoder: _coverEncoder,
            nextId: _nextId,
            root: root,
            entry: entry,
            existing: existing,
            nowOverride: nowOverride,
          );
          run.recordArchiveOutcome(candidate: candidate, outcome: outcome);
        }
        run.advanceProgress(entry.name);
      }
    }

    await Future.wait<void>(
      List<Future<void>>.generate(workerCount, (_) => runWorker()),
    );
  }

  Future<void> _runFolderPass({
    required MountedExternalRoot root,
    required List<PlannedFolderCandidate> candidates,
    required Map<String, LocalBooksRow> existingRowByRel,
    required ExternalScanRun run,
    required ScanCancellationToken? cancelToken,
    required DateTime? nowOverride,
  }) async {
    for (final candidate in candidates) {
      if (cancelToken?.isCancelled == true) break;
      final folder = candidate.folder;
      final existing = existingRowByRel[folder.dirRelPath];
      if (candidate.unchanged && existing != null) {
        run.recordSkipped(
          dirKey: candidate.dirKey,
          seriesId: existing.seriesId,
          name: folder.folderName,
          relativePath: folder.dirRelPath,
        );
      } else {
        try {
          final seriesId = await indexExternalImageFolder(
            db: _db,
            storage: _storage,
            bridge: _bridge,
            coverEncoder: _coverEncoder,
            nextId: _nextId,
            root: root,
            candidate: folder,
            existing: existing,
            nowOverride: nowOverride,
          );
          if (existing == null) {
            run.recordAdded(
              dirKey: candidate.dirKey,
              seriesId: seriesId,
              name: folder.folderName,
              relativePath: folder.dirRelPath,
            );
          } else {
            run.recordUpdated(
              dirKey: candidate.dirKey,
              seriesId: seriesId,
              name: folder.folderName,
              relativePath: folder.dirRelPath,
            );
          }
        } on Object catch (error, stack) {
          AppLogger.instance.warning(
            'ExternalDirectoryScanner',
            'folder ${LogSanitizer.redactPath(folder.dirRelPath)} failed',
            error: error,
            stackTrace: stack,
          );
          run.recordFailure(
            name: folder.folderName,
            relativePath: folder.dirRelPath,
            reason: reasonForScanFailure(error),
          );
        }
      }
      run.advanceProgress(folder.folderName);
    }
  }

  Future<void> _removeMissingMountedBooks({
    required List<LocalBooksRow> existingRows,
    required Set<String> seenRelPaths,
    required ExternalScanRun run,
  }) async {
    var removedCount = 0;
    for (final row in existingRows) {
      final rel = row.sourceRelativePath;
      if (rel != null && !seenRelPaths.contains(rel)) {
        final deleted = await _db.deleteLocalBookFromDb(row.id);
        if (deleted != null) {
          await _progressDb?.purgeLocalBookAssets(deleted.deletedBookIds);
          await _progressDb?.unpinLocalSeries(deleted.deletedSeriesIds);
          for (final cover in deleted.coverRelativePaths) {
            await tryDeleteExternalCoverThumb(_storage, cover);
          }
        }
        run.recordRemoved(
          name: row.name,
          relativePath: row.sourceRelativePath ?? row.relativePath,
        );
        removedCount++;
      }
    }
    if (removedCount > 0) {
      await _db.reclaimSpace();
    }
  }
}
