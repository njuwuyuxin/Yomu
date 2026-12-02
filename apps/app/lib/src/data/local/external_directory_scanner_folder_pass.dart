part of 'external_directory_scanner.dart';

/// 扫描入口的辅助方法（放在 part 里，让 [ExternalDirectoryScanner] 保持精简）。
extension ExternalScannerDocumentsScan on ExternalDirectoryScanner {
  /// 枚举目录树并返回完整性状态：桥接不支持声明完整性时按"完整"处理（保持旧行为）。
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
}

/// 散图文件夹候选的第二轮扫描（放在 part 里，避免 `scanRoot` 所在类型无限膨胀）。
///
/// 为什么单独一轮：压缩包/PDF 走有界并发 worker，而文件夹候选要逐个建立页表并落盘，
/// 两类候选的进度与失败统计必须汇合到同一份 [ExternalScanSummary]。
final class _FolderCandidatePass {
  _FolderCandidatePass({
    required this.db,
    required this.storage,
    required this.bridge,
    required this.coverEncoder,
    required this.nextId,
    required this.root,
    required this.existingByRel,
    required this.seenRelPaths,
    required this.dirToSeriesIds,
    required this.nowOverride,
    required this.onProgress,
    required this.onEvent,
    required this.cancelToken,
    required this.totalCandidates,
  });

  final ProgressDatabase db;
  final LocalComicsStorage storage;
  final ExternalRootsBridge bridge;
  final CoverThumbnailEncoder coverEncoder;
  final String Function(String prefix) nextId;
  final MountedExternalRoot root;
  final Map<String, LocalBooksRow> existingByRel;
  final Set<String> seenRelPaths;
  final Map<String, Set<String>> dirToSeriesIds;
  final DateTime? nowOverride;
  final void Function(ExternalScanProgress progress)? onProgress;
  final void Function(ExternalScanEvent event)? onEvent;
  final ScanCancellationToken? cancelToken;
  final int totalCandidates;

  int added = 0;
  int updated = 0;
  int skipped = 0;
  int failed = 0;
  int processed = 0;
  final List<ExternalScanFailure> failures = <ExternalScanFailure>[];

  void emit(
    ExternalImageFolderCandidate folder,
    ExternalScanEventKind kind, {
    ImportFailureReason? reason,
  }) {
    onEvent?.call(
      ExternalScanEvent(
        rootId: root.id,
        rootName: root.displayName,
        name: folder.folderName,
        relativePath: folder.dirRelPath,
        kind: kind,
        reason: reason,
      ),
    );
  }

  Future<void> run(List<ExternalImageFolderCandidate> candidates) async {
    for (final folder in candidates) {
      if (cancelToken?.isCancelled == true) break;
      seenRelPaths.add(folder.dirRelPath);
      final dirKey = externalParentDirKey(folder.dirRelPath);
      final existing = existingByRel[folder.dirRelPath];
      final unchanged =
          existing != null &&
          existing.sizeBytes == folder.totalBytes &&
          existing.sourceModifiedMs == folder.maxModifiedMs &&
          existing.sourceEtag == folder.fingerprintEtag;
      if (unchanged) {
        skipped++;
        dirToSeriesIds
            .putIfAbsent(dirKey, () => <String>{})
            .add(existing.seriesId);
        emit(folder, ExternalScanEventKind.skipped);
      } else {
        try {
          final seriesId = await indexExternalImageFolder(
            db: db,
            storage: storage,
            bridge: bridge,
            coverEncoder: coverEncoder,
            nextId: nextId,
            root: root,
            candidate: folder,
            existing: existing,
            nowOverride: nowOverride,
          );
          dirToSeriesIds.putIfAbsent(dirKey, () => <String>{}).add(seriesId);
          if (existing == null) {
            added++;
            emit(folder, ExternalScanEventKind.added);
          } else {
            updated++;
            emit(folder, ExternalScanEventKind.updated);
          }
        } on Object catch (error, stack) {
          debugPrint(
            'ExternalDirectoryScanner: folder ${folder.dirRelPath} failed: '
            '$error\n$stack',
          );
          final reason = reasonForScanFailure(error);
          failed++;
          if (failures.length < maxScanFailureDetails) {
            failures.add(
              ExternalScanFailure(name: folder.folderName, reason: reason),
            );
          }
          emit(folder, ExternalScanEventKind.failed, reason: reason);
        }
      }
      processed++;
      onProgress?.call(
        ExternalScanProgress(
          rootId: root.id,
          scanned: processed,
          total: totalCandidates,
          currentName: folder.folderName,
        ),
      );
    }
  }
}
