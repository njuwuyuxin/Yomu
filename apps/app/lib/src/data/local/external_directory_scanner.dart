import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart' show debugPrint;
import 'package:yomu/src/data/local/archive_password_store.dart';
import 'package:yomu/src/data/local/cover_thumbnail_generator.dart';
import 'package:yomu/src/data/local/external_byte_source.dart';
import 'package:yomu/src/data/local/external_folder_scanner_helper.dart';
import 'package:yomu/src/data/local/external_roots_dao.dart';
import 'package:yomu/src/data/local/external_scan_indexer.dart';
import 'package:yomu/src/data/local/external_scan_log.dart';
import 'package:yomu/src/data/local/external_scan_password_pool.dart';
import 'package:yomu/src/data/local/local_catalog_delete_dao.dart';
import 'package:yomu/src/data/local/local_comic_importer_models.dart';
import 'package:yomu/src/data/local/local_comics_storage.dart';
import 'package:yomu/src/data/progress/progress_database.dart';
import 'package:yomu_local_archive/yomu_local_archive.dart';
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

part 'external_directory_scanner_folder_pass.dart';
part 'external_directory_scanner_scan.dart';

/// 外部挂载目录增量扫描器（LMB-09 / ADR 0012）。
///
/// 按 `(mountRootId, sourceRelativePath, sizeBytes, sourceModifiedMs, sourceEtag)` 做差量比对：
/// - 未变更文件直接跳过（零解包、零网络/磁盘 I/O）；
/// - 新增/修改文件原位索引（保留已有 `bookId` 不丢阅读进度与书签）；
/// - `listTree` 抛 [ExternalRootException] 或用户取消时，**绝不清理已有旧索引**；
/// - 远程挂载支持有界并发（默认 3）与逐本落库断点续扫。
final class ExternalDirectoryScanner {
  ExternalDirectoryScanner({
    required ProgressDatabase db,
    required LocalComicsStorage storage,
    required ExternalRootsBridge bridge,
    NativePdfBridge? pdfBridge,
    NativeArchiveBridge? archiveBridge,
    ArchivePasswordStore? passwordStore,
    CoverThumbnailEncoder coverEncoder = encodeDefaultCoverThumbnail,
  }) : _db = db,
       _storage = storage,
       _bridge = bridge,
       _pdfBridge = pdfBridge ?? ChannelNativePdfBridge(),
       _archiveBridge = archiveBridge,
       _passwordStore = passwordStore,
       _coverEncoder = coverEncoder;

  final ProgressDatabase _db;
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
}

Future<int> _removeMissingMountedBooks({
  required ProgressDatabase db,
  required LocalComicsStorage storage,
  required List<LocalBooksRow> existingRows,
  required Set<String> seenRelPaths,
  void Function(LocalBooksRow row)? onRemoved,
}) async {
  var removed = 0;
  for (final row in existingRows) {
    final rel = row.sourceRelativePath;
    if (rel != null && !seenRelPaths.contains(rel)) {
      final deleted = await db.deleteLocalBookFromDb(row.id);
      if (deleted != null) {
        for (final cover in deleted.coverRelativePaths) {
          await tryDeleteExternalCoverThumb(storage, cover);
        }
      }
      onRemoved?.call(row);
      removed++;
    }
  }
  if (removed > 0) {
    await db.reclaimSpace();
  }
  return removed;
}
