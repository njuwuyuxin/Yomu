part of 'external_directory_scanner.dart';

/// 单根扫描主流程（放在 part 里，让 [ExternalDirectoryScanner] 保持精简）。
extension ExternalScannerScanRoot on ExternalDirectoryScanner {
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
    final entries = listing.entries;
    if (cancelToken?.isCancelled == true) {
      return const ExternalScanSummary(cancelled: true);
    }

    final archiveCandidates = <ExternalTreeEntry>[
      for (final e in entries)
        if (!e.isDirectory && isExternalScannableComicFile(e.relativePath)) e,
    ]..sort((a, b) => naturalCompare(a.relativePath, b.relativePath));
    final folderCandidates = collectExternalImageFolderCandidates(entries);
    final totalCandidates = archiveCandidates.length + folderCandidates.length;

    final existingRows = await _db.booksForMountedRoot(root.id);

    // 目录"看起来空了"有两种可能：用户真的删光了，或者挂载掉了/权限被回收导致
    // 枚举返回空。后者绝不能当成"所有书都被删除"——先探测授权，再决定是否允许清理。
    if (entries.isEmpty && existingRows.isNotEmpty) {
      if (!listing.complete) {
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
    final existingByRel = <String, LocalBooksRow>{
      for (final row in existingRows)
        if (row.sourceRelativePath != null) row.sourceRelativePath!: row,
    };

    final seenRelPaths = <String>{};
    final dirToSeriesIds = <String, Set<String>>{};
    final passwordPool = ExternalScanPasswordPool.fromEntries(
      archiveCandidates,
      commonPasswords:
          await _passwordStore?.loadCommonPasswords() ?? const <String>[],
    );
    var added = 0;
    var updated = 0;
    var skipped = 0;
    var removed = 0;
    var failed = 0;
    var cloudPlaceholders = 0;
    var processedCount = 0;
    final failures = <ExternalScanFailure>[];

    void recordFailure(String name, ImportFailureReason reason) {
      if (failures.length >= maxScanFailureDetails) return;
      failures.add(ExternalScanFailure(name: name, reason: reason));
    }

    void emit(
      ExternalTreeEntry entry,
      ExternalScanEventKind kind, {
      ImportFailureReason? reason,
    }) {
      onEvent?.call(
        ExternalScanEvent(
          rootId: root.id,
          rootName: root.displayName,
          name: entry.name,
          relativePath: entry.relativePath,
          kind: kind,
          reason: reason,
        ),
      );
    }

    final workerCount = (concurrency ?? (root.kind.isRemote ? 3 : 1)).clamp(
      1,
      8,
    );
    var nextIndex = 0;

    if (totalCandidates > 0) {
      onProgress?.call(
        ExternalScanProgress(
          rootId: root.id,
          scanned: 0,
          total: totalCandidates,
          currentName: archiveCandidates.isNotEmpty
              ? archiveCandidates.first.name
              : folderCandidates.first.folderName,
        ),
      );
    }

    Future<void> runWorker() async {
      while (true) {
        if (cancelToken?.isCancelled == true) return;
        if (nextIndex >= archiveCandidates.length) return;
        final idx = nextIndex++;
        final entry = archiveCandidates[idx];
        seenRelPaths.add(entry.relativePath);
        final dirKey = externalParentDirKey(entry.relativePath);

        final existing = existingByRel[entry.relativePath];
        final etagMatches =
            entry.etag == null || existing?.sourceEtag == entry.etag;
        // 之前因加密锁住仅建了 0 页惰性索引的本地书，在复扫时重新尝试解锁以便补齐页表与封面。
        final retryLockedLocal =
            existing != null &&
            existing.pagesCount == 0 &&
            !entry.isCloudPlaceholder &&
            !root.kind.isRemote;
        final unchanged =
            existing != null &&
            !retryLockedLocal &&
            existing.sizeBytes == entry.sizeBytes &&
            existing.sourceModifiedMs == entry.lastModifiedMs &&
            etagMatches &&
            existing.isCloudPlaceholder == entry.isCloudPlaceholder &&
            existing.relativePath == entry.uri;

        if (unchanged) {
          skipped++;
          if (entry.isCloudPlaceholder) cloudPlaceholders++;
          dirToSeriesIds
              .putIfAbsent(dirKey, () => <String>{})
              .add(existing.seriesId);
          emit(entry, ExternalScanEventKind.skipped);
        } else {
          final outcome = await scanExternalArchiveCandidate(
            db: _db,
            storage: _storage,
            bridge: _bridge,
            pdfBridge: _pdfBridge,
            archiveBridge: _archiveBridge,
            passwordStore: _passwordStore,
            passwordPool: passwordPool,
            dirKey: dirKey,
            coverEncoder: _coverEncoder,
            nextId: _nextId,
            root: root,
            entry: entry,
            existing: existing,
            nowOverride: nowOverride,
          );
          if (outcome.seriesId != null) {
            dirToSeriesIds
                .putIfAbsent(dirKey, () => <String>{})
                .add(outcome.seriesId!);
            if (entry.isCloudPlaceholder) cloudPlaceholders++;
            switch (outcome.status) {
              case ExternalArchiveIndexStatus.added:
                added++;
                emit(entry, ExternalScanEventKind.added);
              case ExternalArchiveIndexStatus.updated:
                updated++;
                emit(entry, ExternalScanEventKind.updated);
              case ExternalArchiveIndexStatus.skipped:
                skipped++;
                emit(entry, ExternalScanEventKind.skipped);
              case ExternalArchiveIndexStatus.failed:
                failed++;
                final reason = outcome.reason ?? ImportFailureReason.unknown;
                recordFailure(entry.name, reason);
                emit(entry, ExternalScanEventKind.failed, reason: reason);
            }
          } else {
            failed++;
            final reason = outcome.reason ?? ImportFailureReason.unknown;
            recordFailure(entry.name, reason);
            emit(entry, ExternalScanEventKind.failed, reason: reason);
          }
        }
        processedCount++;
        onProgress?.call(
          ExternalScanProgress(
            rootId: root.id,
            scanned: processedCount,
            total: totalCandidates,
            currentName: entry.name,
          ),
        );
      }
    }

    await Future.wait<void>(
      List<Future<void>>.generate(workerCount, (_) => runWorker()),
    );

    // 扫描纯散图漫画文件夹候选（不含压缩包/PDF 的目录，本地与网盘外部挂载统一支持，RM-09）。
    final folderPass = _FolderCandidatePass(
      db: _db,
      storage: _storage,
      bridge: _bridge,
      coverEncoder: _coverEncoder,
      nextId: _nextId,
      root: root,
      existingByRel: existingByRel,
      seenRelPaths: seenRelPaths,
      dirToSeriesIds: dirToSeriesIds,
      nowOverride: nowOverride,
      onProgress: onProgress,
      onEvent: onEvent,
      cancelToken: cancelToken,
      totalCandidates: totalCandidates,
    );
    await folderPass.run(folderCandidates);
    added += folderPass.added;
    updated += folderPass.updated;
    skipped += folderPass.skipped;
    failed += folderPass.failed;
    processedCount = folderPass.processed;
    for (final failure in folderPass.failures) {
      recordFailure(failure.name, failure.reason);
    }

    final wasCancelled = cancelToken?.isCancelled == true;
    if (!wasCancelled) {
      await applyExternalSidecarCovers(
        db: _db,
        storage: _storage,
        bridge: _bridge,
        coverEncoder: _coverEncoder,
        root: root,
        allEntries: entries,
        dirToSeriesIds: dirToSeriesIds,
      );

      // 枚举不完整时**绝不**清理：没出现在列表里的书可能只是没被读到。
      if (listing.complete) {
        removed = await _removeMissingMountedBooks(
          db: _db,
          storage: _storage,
          existingRows: existingRows,
          seenRelPaths: seenRelPaths,
          onRemoved: (LocalBooksRow row) => onEvent?.call(
            ExternalScanEvent(
              rootId: root.id,
              rootName: root.displayName,
              name: row.name,
              relativePath: row.sourceRelativePath ?? row.relativePath,
              kind: ExternalScanEventKind.removed,
            ),
          ),
        );
      }
    }

    final activeBooks = (await _db.booksForMountedRoot(root.id)).length;
    await _db.updateMountedRootScanStats(
      rootId: root.id,
      booksCount: activeBooks,
      scannedAt: nowOverride ?? DateTime.now(),
    );

    onProgress?.call(
      ExternalScanProgress(
        rootId: root.id,
        scanned: wasCancelled ? processedCount : totalCandidates,
        total: totalCandidates,
        currentName: '',
      ),
    );

    return ExternalScanSummary(
      added: added,
      updated: updated,
      skipped: skipped,
      removed: removed,
      failed: failed,
      cloudPlaceholders: cloudPlaceholders,
      cancelled: wasCancelled,
      incomplete: listing.isTruncated,
      unreadableDirs: listing.unreadableDirs,
      failures: List<ExternalScanFailure>.unmodifiable(failures),
    );
  }
}
