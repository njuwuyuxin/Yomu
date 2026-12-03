import 'package:yomu/src/data/local/external_byte_source.dart';
import 'package:yomu/src/data/local/external_scan_indexer.dart';
import 'package:yomu/src/data/local/external_scan_log.dart';
import 'package:yomu/src/data/local/external_scan_planner.dart';
import 'package:yomu/src/data/local/local_comic_importer_models.dart';
import 'package:yomu_platform/yomu_platform.dart';

/// 单次外部目录扫描会话的状态累加器：
/// 归档并发 worker 与散图文件夹扫描阶段共用同一份进度与计数，
/// 保证 `processed` 单调推进、失败明细有界截断、目录→系列映射一致汇聚。
final class ExternalScanRun {
  ExternalScanRun({
    required this.root,
    required this.totalCandidates,
    this.onProgress,
    this.onEvent,
  });

  final MountedExternalRoot root;
  final int totalCandidates;
  final void Function(ExternalScanProgress progress)? onProgress;
  final void Function(ExternalScanEvent event)? onEvent;

  final Map<String, Set<String>> dirToSeriesIds = <String, Set<String>>{};
  final List<ExternalScanFailure> _failures = <ExternalScanFailure>[];

  int added = 0;
  int updated = 0;
  int skipped = 0;
  int removed = 0;
  int failed = 0;
  int cloudPlaceholders = 0;
  int processed = 0;

  void linkDirSeries(String dirKey, String seriesId) {
    dirToSeriesIds.putIfAbsent(dirKey, () => <String>{}).add(seriesId);
  }

  void reportStart(String? firstCandidateName) {
    if (totalCandidates <= 0 || firstCandidateName == null) return;
    onProgress?.call(
      ExternalScanProgress(
        rootId: root.id,
        scanned: 0,
        total: totalCandidates,
        currentName: firstCandidateName,
      ),
    );
  }

  void recordSkipped({
    required String dirKey,
    required String seriesId,
    required String name,
    required String relativePath,
    bool isCloudPlaceholder = false,
  }) {
    skipped++;
    if (isCloudPlaceholder) cloudPlaceholders++;
    linkDirSeries(dirKey, seriesId);
    _emit(
      name: name,
      relativePath: relativePath,
      kind: ExternalScanEventKind.skipped,
    );
  }

  void recordAdded({
    required String dirKey,
    required String seriesId,
    required String name,
    required String relativePath,
    bool isCloudPlaceholder = false,
  }) {
    added++;
    if (isCloudPlaceholder) cloudPlaceholders++;
    linkDirSeries(dirKey, seriesId);
    _emit(
      name: name,
      relativePath: relativePath,
      kind: ExternalScanEventKind.added,
    );
  }

  void recordUpdated({
    required String dirKey,
    required String seriesId,
    required String name,
    required String relativePath,
    bool isCloudPlaceholder = false,
  }) {
    updated++;
    if (isCloudPlaceholder) cloudPlaceholders++;
    linkDirSeries(dirKey, seriesId);
    _emit(
      name: name,
      relativePath: relativePath,
      kind: ExternalScanEventKind.updated,
    );
  }

  void recordFailure({
    required String name,
    required String relativePath,
    required ImportFailureReason reason,
  }) {
    failed++;
    if (_failures.length < maxScanFailureDetails) {
      _failures.add(ExternalScanFailure(name: name, reason: reason));
    }
    _emit(
      name: name,
      relativePath: relativePath,
      kind: ExternalScanEventKind.failed,
      reason: reason,
    );
  }

  void recordArchiveOutcome({
    required PlannedArchiveCandidate candidate,
    required ({
      String? seriesId,
      ExternalArchiveIndexStatus status,
      ImportFailureReason? reason,
    })
    outcome,
  }) {
    final entry = candidate.entry;
    final seriesId = outcome.seriesId;
    if (seriesId == null) {
      recordFailure(
        name: entry.name,
        relativePath: entry.relativePath,
        reason: outcome.reason ?? ImportFailureReason.unknown,
      );
      return;
    }
    switch (outcome.status) {
      case ExternalArchiveIndexStatus.added:
        recordAdded(
          dirKey: candidate.dirKey,
          seriesId: seriesId,
          name: entry.name,
          relativePath: entry.relativePath,
          isCloudPlaceholder: entry.isCloudPlaceholder,
        );
      case ExternalArchiveIndexStatus.updated:
        recordUpdated(
          dirKey: candidate.dirKey,
          seriesId: seriesId,
          name: entry.name,
          relativePath: entry.relativePath,
          isCloudPlaceholder: entry.isCloudPlaceholder,
        );
      case ExternalArchiveIndexStatus.skipped:
        recordSkipped(
          dirKey: candidate.dirKey,
          seriesId: seriesId,
          name: entry.name,
          relativePath: entry.relativePath,
          isCloudPlaceholder: entry.isCloudPlaceholder,
        );
      case ExternalArchiveIndexStatus.failed:
        linkDirSeries(candidate.dirKey, seriesId);
        recordFailure(
          name: entry.name,
          relativePath: entry.relativePath,
          reason: outcome.reason ?? ImportFailureReason.unknown,
        );
    }
  }

  void recordFolderOutcome({
    required PlannedFolderCandidate candidate,
    required ({
      String? seriesId,
      ExternalArchiveIndexStatus status,
      ImportFailureReason? reason,
    })
    outcome,
  }) {
    final folder = candidate.folder;
    final seriesId = outcome.seriesId;
    if (seriesId == null ||
        outcome.status == ExternalArchiveIndexStatus.failed) {
      recordFailure(
        name: folder.folderName,
        relativePath: folder.dirRelPath,
        reason: outcome.reason ?? ImportFailureReason.unknown,
      );
      return;
    }
    if (outcome.status == ExternalArchiveIndexStatus.added) {
      recordAdded(
        dirKey: candidate.dirKey,
        seriesId: seriesId,
        name: folder.folderName,
        relativePath: folder.dirRelPath,
      );
    } else {
      recordUpdated(
        dirKey: candidate.dirKey,
        seriesId: seriesId,
        name: folder.folderName,
        relativePath: folder.dirRelPath,
      );
    }
  }

  void recordRemoved({required String name, required String relativePath}) {
    removed++;
    _emit(
      name: name,
      relativePath: relativePath,
      kind: ExternalScanEventKind.removed,
    );
  }

  void advanceProgress(String currentName) {
    processed++;
    onProgress?.call(
      ExternalScanProgress(
        rootId: root.id,
        scanned: processed,
        total: totalCandidates,
        currentName: currentName,
      ),
    );
  }

  void reportComplete({required bool cancelled}) {
    onProgress?.call(
      ExternalScanProgress(
        rootId: root.id,
        scanned: cancelled ? processed : totalCandidates,
        total: totalCandidates,
        currentName: '',
      ),
    );
  }

  ExternalScanSummary buildSummary({
    required bool cancelled,
    required bool incomplete,
    required int unreadableDirs,
  }) => ExternalScanSummary(
    added: added,
    updated: updated,
    skipped: skipped,
    removed: removed,
    failed: failed,
    cloudPlaceholders: cloudPlaceholders,
    cancelled: cancelled,
    incomplete: incomplete,
    unreadableDirs: unreadableDirs,
    failures: List<ExternalScanFailure>.unmodifiable(_failures),
  );

  void _emit({
    required String name,
    required String relativePath,
    required ExternalScanEventKind kind,
    ImportFailureReason? reason,
  }) {
    onEvent?.call(
      ExternalScanEvent(
        rootId: root.id,
        rootName: root.displayName,
        name: name,
        relativePath: relativePath,
        kind: kind,
        reason: reason,
      ),
    );
  }
}
