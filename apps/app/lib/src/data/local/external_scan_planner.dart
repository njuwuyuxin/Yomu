import 'package:yomu/src/data/local/external_byte_source.dart';
import 'package:yomu/src/data/local/external_folder_scanner_helper.dart';
import 'package:yomu/src/data/local/local_catalog_database.dart';
import 'package:yomu_local_archive/yomu_local_archive.dart';
import 'package:yomu_platform/yomu_platform.dart';

/// 既有索引书的轻量比对快照（剥离 Drift 行依赖，支持纯内存单元测试增量差量规则）。
final class ExternalBookFingerprint {
  const ExternalBookFingerprint({
    required this.id,
    required this.seriesId,
    required this.relativePath,
    required this.sourceRelativePath,
    required this.sizeBytes,
    required this.pagesCount,
    this.sourceModifiedMs,
    this.sourceEtag,
    this.isCloudPlaceholder = false,
  });

  factory ExternalBookFingerprint.fromRow(LocalBooksRow row) =>
      ExternalBookFingerprint(
        id: row.id,
        seriesId: row.seriesId,
        relativePath: row.relativePath,
        sourceRelativePath: row.sourceRelativePath ?? '',
        sizeBytes: row.sizeBytes,
        pagesCount: row.pagesCount,
        sourceModifiedMs: row.sourceModifiedMs,
        sourceEtag: row.sourceEtag,
        isCloudPlaceholder: row.isCloudPlaceholder,
      );

  final String id;
  final String seriesId;
  final String relativePath;
  final String sourceRelativePath;
  final int sizeBytes;
  final int pagesCount;
  final int? sourceModifiedMs;
  final String? sourceEtag;
  final bool isCloudPlaceholder;
}

/// 单个归档/PDF 候选文件的差量判定结果。
final class PlannedArchiveCandidate {
  const PlannedArchiveCandidate({
    required this.entry,
    required this.dirKey,
    required this.unchanged,
    this.existing,
  });

  final ExternalTreeEntry entry;
  final String dirKey;
  final bool unchanged;
  final ExternalBookFingerprint? existing;
}

/// 单个散图漫画文件夹候选的差量判定结果。
final class PlannedFolderCandidate {
  const PlannedFolderCandidate({
    required this.folder,
    required this.dirKey,
    required this.unchanged,
    this.existing,
  });

  final ExternalImageFolderCandidate folder;
  final String dirKey;
  final bool unchanged;
  final ExternalBookFingerprint? existing;
}

/// 单根外部目录扫描的完整纯规划结果（零 I/O、零 DB 副作用）。
final class ExternalScanPlan {
  const ExternalScanPlan({
    required this.archives,
    required this.folders,
    required this.seenRelPaths,
  });

  final List<PlannedArchiveCandidate> archives;
  final List<PlannedFolderCandidate> folders;
  final Set<String> seenRelPaths;

  int get totalCandidates => archives.length + folders.length;

  String? get firstCandidateName {
    if (archives.isNotEmpty) return archives.first.entry.name;
    if (folders.isNotEmpty) return folders.first.folder.folderName;
    return null;
  }
}

/// 判断单个压缩包/PDF 候选是否未发生变更、可直接跳过（零解包、零网络 I/O）。
///
/// 之前因加密锁住仅建了 0 页惰性索引的本地书，在复扫时强制重新尝试解锁以补齐页表与封面。
bool isExternalArchiveUnchanged({
  required ExternalTreeEntry entry,
  required ExternalBookFingerprint? existing,
  required bool isRemoteRoot,
}) {
  if (existing == null) return false;
  final etagMatches = entry.etag == null || existing.sourceEtag == entry.etag;
  final retryLockedLocal =
      existing.pagesCount == 0 && !entry.isCloudPlaceholder && !isRemoteRoot;
  return !retryLockedLocal &&
      existing.sizeBytes == entry.sizeBytes &&
      existing.sourceModifiedMs == entry.lastModifiedMs &&
      etagMatches &&
      existing.isCloudPlaceholder == entry.isCloudPlaceholder &&
      existing.relativePath == entry.uri;
}

/// 判断单个散图文件夹候选是否未发生变更。
bool isExternalFolderUnchanged({
  required ExternalImageFolderCandidate folder,
  required ExternalBookFingerprint? existing,
}) {
  if (existing == null) return false;
  return existing.sizeBytes == folder.totalBytes &&
      existing.sourceModifiedMs == folder.maxModifiedMs &&
      existing.sourceEtag == folder.fingerprintEtag;
}

/// 根据目录树快照与既有索引，纯计算归档候选、散图文件夹候选及差量跳过计划。
ExternalScanPlan planExternalRootScan({
  required List<ExternalTreeEntry> entries,
  required List<ExternalBookFingerprint> existingBooks,
  required bool isRemoteRoot,
}) {
  final existingByRel = <String, ExternalBookFingerprint>{
    for (final book in existingBooks)
      if (book.sourceRelativePath.isNotEmpty) book.sourceRelativePath: book,
  };

  final archiveEntries = <ExternalTreeEntry>[
    for (final e in entries)
      if (!e.isDirectory && isExternalScannableComicFile(e.relativePath)) e,
  ]..sort((a, b) => naturalCompare(a.relativePath, b.relativePath));

  final folderCandidates = collectExternalImageFolderCandidates(entries);
  final seenRelPaths = <String>{};

  final archives = <PlannedArchiveCandidate>[];
  for (final entry in archiveEntries) {
    seenRelPaths.add(entry.relativePath);
    final existing = existingByRel[entry.relativePath];
    archives.add(
      PlannedArchiveCandidate(
        entry: entry,
        dirKey: externalParentDirKey(entry.relativePath),
        existing: existing,
        unchanged: isExternalArchiveUnchanged(
          entry: entry,
          existing: existing,
          isRemoteRoot: isRemoteRoot,
        ),
      ),
    );
  }

  final folders = <PlannedFolderCandidate>[];
  for (final folder in folderCandidates) {
    seenRelPaths.add(folder.dirRelPath);
    final existing = existingByRel[folder.dirRelPath];
    folders.add(
      PlannedFolderCandidate(
        folder: folder,
        dirKey: externalParentDirKey(folder.dirRelPath),
        existing: existing,
        unchanged: isExternalFolderUnchanged(
          folder: folder,
          existing: existing,
        ),
      ),
    );
  }

  return ExternalScanPlan(
    archives: archives,
    folders: folders,
    seenRelPaths: seenRelPaths,
  );
}
