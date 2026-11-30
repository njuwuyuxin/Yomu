import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart' show debugPrint;
import 'package:flutter/services.dart' show PlatformException;
import 'package:yomu/src/data/local/comic_reader_factory.dart';
import 'package:yomu/src/data/local/cover_thumbnail_generator.dart';
import 'package:yomu/src/data/local/external_byte_source.dart';
import 'package:yomu/src/data/local/local_catalog_write_dao.dart';
import 'package:yomu/src/data/local/local_comic_importer_models.dart';
import 'package:yomu/src/data/local/local_comics_storage.dart';
import 'package:yomu/src/data/progress/progress_database.dart';
import 'package:yomu_local_archive/yomu_local_archive.dart';
import 'package:yomu_platform/yomu_platform.dart';

/// 索引单个外部挂载目录条目（封装异常降级、iCloud 占位处理与封面缩略图落盘）。
Future<({String? seriesId})> scanExternalArchiveCandidate({
  required ProgressDatabase db,
  required LocalComicsStorage storage,
  required ExternalRootsBridge bridge,
  required NativePdfBridge pdfBridge,
  required CoverThumbnailEncoder coverEncoder,
  required String Function(String prefix) nextId,
  required MountedExternalRoot root,
  required ExternalTreeEntry entry,
  required LocalBooksRow? existing,
  required DateTime? nowOverride,
}) async {
  try {
    final seriesId = await _indexExternalArchiveEntry(
      db: db,
      storage: storage,
      bridge: bridge,
      pdfBridge: pdfBridge,
      coverEncoder: coverEncoder,
      nextId: nextId,
      root: root,
      entry: entry,
      existing: existing,
      nowOverride: nowOverride,
    );
    return (seriesId: seriesId);
  } on ExternalRootException catch (error) {
    debugPrint(
      'ExternalDirectoryScanner: remote error ${entry.relativePath} ($error)',
    );
    return (seriesId: null);
  } on ArchiveException catch (error) {
    debugPrint('ExternalDirectoryScanner: skip ${entry.relativePath} ($error)');
    return (seriesId: null);
  } on FileSystemException catch (error) {
    debugPrint(
      'ExternalDirectoryScanner: io error ${entry.relativePath} ($error)',
    );
    return (seriesId: null);
  } on TimeoutException catch (error) {
    debugPrint(
      'ExternalDirectoryScanner: timeout ${entry.relativePath} ($error)',
    );
    return (seriesId: null);
  } on PlatformException catch (error) {
    debugPrint(
      'ExternalDirectoryScanner: platform error ${entry.relativePath} ($error)',
    );
    return (seriesId: null);
  } on FormatException catch (error) {
    debugPrint(
      'ExternalDirectoryScanner: format error ${entry.relativePath} ($error)',
    );
    return (seriesId: null);
  } on RangeError catch (error) {
    debugPrint(
      'ExternalDirectoryScanner: range error ${entry.relativePath} ($error)',
    );
    return (seriesId: null);
  } on StateError catch (error) {
    debugPrint(
      'ExternalDirectoryScanner: state error ${entry.relativePath} ($error)',
    );
    return (seriesId: null);
  }
}

Future<String> _indexExternalArchiveEntry({
  required ProgressDatabase db,
  required LocalComicsStorage storage,
  required ExternalRootsBridge bridge,
  required NativePdfBridge pdfBridge,
  required CoverThumbnailEncoder coverEncoder,
  required String Function(String prefix) nextId,
  required MountedExternalRoot root,
  required ExternalTreeEntry entry,
  required LocalBooksRow? existing,
  required DateTime? nowOverride,
}) async {
  final bookId = existing?.id ?? nextId('b');
  final safeFolder = bookId.replaceAll(':', '_');
  final parentFolder = parentFolderFromRelativePath(entry.relativePath);
  final isPdf = isExternalPdfPath(entry.name);
  final isNativeArchive = isExternalNativeArchivePath(entry.name);
  final useBridge = root.kind != ExternalRootKind.localDirectory;
  final inferred = inferTitlesFromFileName(
    entry.name,
    parentFolderName: parentFolder,
  );

  // 远程 PDF / CBR / CB7 扫描期零全量下载：按文件名轻量建索引，首次打开阅读时再按需流式暂存（ADR 0012）。
  if (root.kind.isRemote && (isPdf || isNativeArchive)) {
    final lower = entry.name.toLowerCase();
    final lazyKind = isPdf
        ? LocalStorageKind.remotePdf
        : (lower.endsWith('.cb7') || lower.endsWith('.7z'))
        ? LocalStorageKind.remoteCb7
        : LocalStorageKind.remoteCbr;
    final inserted = await db.insertImportedLocalBook(
      LocalBookImportDraft(
        bookId: bookId,
        seriesIdOverride: existing?.seriesId,
        seriesTitle: inferred.seriesTitle,
        bookName: inferred.bookTitle,
        number: inferred.number,
        numberSort: inferred.numberSort,
        storageKind: lazyKind.wireValue,
        relativePath: entry.uri,
        sizeBytes: entry.sizeBytes,
        pages: const <ArchivePageEntry>[],
        mountRootId: root.id,
        sourceRelativePath: entry.relativePath,
        sourceModifiedMs: entry.lastModifiedMs,
        sourceEtag: entry.etag,
      ),
      generateSeriesId: () => nextId('s'),
      nowOverride: nowOverride,
    );
    return inserted.seriesId;
  }

  if (entry.isCloudPlaceholder) {
    final placeholderKind = isPdf
        ? (useBridge ? LocalStorageKind.safPdf : LocalStorageKind.extPdf)
        : (useBridge ? LocalStorageKind.safZip : LocalStorageKind.extZip);
    final inserted = await db.insertImportedLocalBook(
      LocalBookImportDraft(
        bookId: bookId,
        seriesIdOverride: existing?.seriesId,
        seriesTitle: inferred.seriesTitle,
        bookName: inferred.bookTitle,
        number: inferred.number,
        numberSort: inferred.numberSort,
        storageKind: placeholderKind.wireValue,
        relativePath: entry.uri,
        sizeBytes: entry.sizeBytes,
        pages: const <ArchivePageEntry>[],
        mountRootId: root.id,
        sourceRelativePath: entry.relativePath,
        sourceModifiedMs: entry.lastModifiedMs,
        sourceEtag: entry.etag,
        isCloudPlaceholder: true,
      ),
      generateSeriesId: () => nextId('s'),
      nowOverride: nowOverride,
    );
    return inserted.seriesId;
  }

  final reader = await openExternalEntryReaderForScan(
    bridge: bridge,
    pdfBridge: pdfBridge,
    root: root,
    entry: entry,
  );
  try {
    final storageKind = LocalStorageKind.forExternalReader(
      reader,
      useBridge: useBridge,
      isRemote: root.kind.isRemote,
    ).wireValue;
    final committed = await commitComicReaderToDatabase(
      db: db,
      storage: storage,
      coverEncoder: coverEncoder,
      bookId: bookId,
      safeFolder: safeFolder,
      storageKind: storageKind,
      relativePath: entry.uri,
      sizeBytes: entry.sizeBytes,
      displayName: entry.name,
      parentFolderName: parentFolder,
      reader: reader,
      generateSeriesId: () => nextId('s'),
      seriesIdOverride: existing?.seriesId,
      mountRootId: root.id,
      sourceRelativePath: entry.relativePath,
      sourceModifiedMs: entry.lastModifiedMs,
      sourceEtag: entry.etag,
      nowOverride: nowOverride,
    );
    return committed.seriesId;
  } finally {
    await reader.close();
  }
}

/// 清理已删除外部书籍对应的本机封面缩略图缓存（静默忽略文件缺失）。
Future<void> tryDeleteExternalCoverThumb(
  LocalComicsStorage storage,
  String relPath,
) async {
  try {
    final f = await storage.resolveFile(relPath);
    if (await f.exists()) await f.delete();
  } on FileSystemException {
    // 忽略缩略图清理失败。
  }
}
