import 'dart:io';

import 'package:yomu/src/data/logging/app_logger.dart';
import 'package:yomu/src/data/logging/log_sanitizer.dart';
import 'package:yomu/src/data/local/archive_password_store.dart';
import 'package:yomu/src/data/local/comic_reader_factory.dart';
import 'package:yomu/src/data/local/cover_thumbnail_generator.dart';
import 'package:yomu/src/data/local/external_byte_source.dart';
import 'package:yomu/src/data/local/external_scan_password_pool.dart';
import 'package:yomu/src/data/local/local_catalog_delete_dao.dart';
import 'package:yomu/src/data/local/local_catalog_write_dao.dart';
import 'package:yomu/src/data/local/local_comic_importer_models.dart';
import 'package:yomu/src/data/local/local_comics_storage.dart';
import 'package:yomu/src/data/local/local_catalog_database.dart';
import 'package:yomu/src/data/progress/progress_database.dart';
import 'package:yomu_local_archive/yomu_local_archive.dart';
import 'package:yomu_platform/yomu_platform.dart';

/// 单条外部归档/PDF 候选的索引结果分类。
enum ExternalArchiveIndexStatus { added, updated, skipped, failed }

/// 索引单个外部挂载目录条目（封装异常降级、加密静默解锁/锁定占位建索引、iCloud 占位与封面落盘）。
///
/// 失败时同时返回结构化原因，供扫描横幅给出"为什么没导入"。
Future<
  ({
    String? seriesId,
    ExternalArchiveIndexStatus status,
    ImportFailureReason? reason,
  })
>
scanExternalArchiveCandidate({
  required LocalCatalogDatabase db,
  required LocalComicsStorage storage,
  required ExternalRootsBridge bridge,
  required NativePdfBridge pdfBridge,
  NativeArchiveBridge? archiveBridge,
  ArchivePasswordStore? passwordStore,
  ExternalScanPasswordPool? passwordPool,
  String dirKey = '',
  required CoverThumbnailEncoder coverEncoder,
  required String Function(String prefix) nextId,
  required MountedExternalRoot root,
  required ExternalTreeEntry entry,
  required LocalBooksRow? existing,
  required DateTime? nowOverride,
}) async {
  try {
    final indexed = await _indexExternalArchiveEntry(
      db: db,
      storage: storage,
      bridge: bridge,
      pdfBridge: pdfBridge,
      archiveBridge: archiveBridge,
      passwordStore: passwordStore,
      passwordPool: passwordPool,
      dirKey: dirKey,
      coverEncoder: coverEncoder,
      nextId: nextId,
      root: root,
      entry: entry,
      existing: existing,
      nowOverride: nowOverride,
    );
    return (seriesId: indexed.seriesId, status: indexed.status, reason: null);
  } on Object catch (error, stack) {
    AppLogger.instance.warning(
      'ExternalDirectoryScanner',
      'skip ${LogSanitizer.redactPath(entry.relativePath)}',
      error: error,
      stackTrace: stack,
    );
    return (
      seriesId: null,
      status: ExternalArchiveIndexStatus.failed,
      reason: reasonForScanFailure(error),
    );
  }
}

Future<({String seriesId, ExternalArchiveIndexStatus status})>
_indexExternalArchiveEntry({
  required LocalCatalogDatabase db,
  required LocalComicsStorage storage,
  required ExternalRootsBridge bridge,
  required NativePdfBridge pdfBridge,
  required NativeArchiveBridge? archiveBridge,
  required ArchivePasswordStore? passwordStore,
  required ExternalScanPasswordPool? passwordPool,
  required String dirKey,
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
  final mutateStatus = existing == null
      ? ExternalArchiveIndexStatus.added
      : ExternalArchiveIndexStatus.updated;

  // 远程 PDF / CBR / CB7 或 iOS iCloud 占位：扫描期轻量建索引，打开阅读时按需拉取。
  if ((root.kind.isRemote && (isPdf || isNativeArchive)) ||
      entry.isCloudPlaceholder) {
    final lazyKind = lazyStorageKindForExternalEntry(entry, root: root);
    final inserted = await _insertLazyExternalBook(
      db: db,
      bookId: bookId,
      existing: existing,
      inferred: inferred,
      storageKind: lazyKind.wireValue,
      root: root,
      entry: entry,
      isCloudPlaceholder: entry.isCloudPlaceholder,
      nextId: nextId,
      nowOverride: nowOverride,
    );
    return (seriesId: inserted.seriesId, status: mutateStatus);
  }

  final opened = await _openReaderOrTryUnlock(
    bridge: bridge,
    pdfBridge: pdfBridge,
    archiveBridge: archiveBridge,
    passwordStore: passwordStore,
    passwordPool: passwordPool,
    dirKey: dirKey,
    root: root,
    entry: entry,
    existing: existing,
  );

  // 加密文件当前未能自动解锁（密码未录入或系统 PDF 引擎版本不支持密码）：
  // 仍按惰性记录保留在书库与文件夹树中，点击阅读时可输入密码解锁并自动回填页表，避免漫画扫描缺失。
  if (opened == null) {
    final etagMatches =
        entry.etag == null || existing?.sourceEtag == entry.etag;
    final stillLockedUnchanged =
        existing != null &&
        existing.pagesCount == 0 &&
        existing.sizeBytes == entry.sizeBytes &&
        existing.sourceModifiedMs == entry.lastModifiedMs &&
        etagMatches &&
        !existing.isCloudPlaceholder &&
        existing.relativePath == entry.uri;
    if (stillLockedUnchanged) {
      return (
        seriesId: existing.seriesId,
        status: ExternalArchiveIndexStatus.skipped,
      );
    }
    final lockedKind = lazyStorageKindForExternalEntry(entry, root: root);
    final inserted = await _insertLazyExternalBook(
      db: db,
      bookId: bookId,
      existing: existing,
      inferred: inferred,
      storageKind: lockedKind.wireValue,
      root: root,
      entry: entry,
      isCloudPlaceholder: false,
      nextId: nextId,
      nowOverride: nowOverride,
    );
    return (seriesId: inserted.seriesId, status: mutateStatus);
  }

  final reader = opened.reader;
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
      previousCoverThumbPath: existing?.coverThumbPath,
      mountRootId: root.id,
      sourceRelativePath: entry.relativePath,
      sourceModifiedMs: entry.lastModifiedMs,
      sourceEtag: entry.etag,
      nowOverride: nowOverride,
    );
    final pwd = opened.password;
    if (pwd != null && pwd.isNotEmpty) {
      await passwordStore?.saveBookPassword(bookId, pwd);
      passwordPool?.recordUnlocked(pwd, dirKey: dirKey);
    }
    return (seriesId: committed.seriesId, status: mutateStatus);
  } finally {
    await reader.close();
  }
}

Future<({ComicArchiveReader reader, String? password})?>
_openReaderOrTryUnlock({
  required ExternalRootsBridge bridge,
  required NativePdfBridge pdfBridge,
  required NativeArchiveBridge? archiveBridge,
  required ArchivePasswordStore? passwordStore,
  required ExternalScanPasswordPool? passwordPool,
  required String dirKey,
  required MountedExternalRoot root,
  required ExternalTreeEntry entry,
  required LocalBooksRow? existing,
}) async {
  try {
    final reader = await openExternalEntryReaderForScan(
      bridge: bridge,
      pdfBridge: pdfBridge,
      archiveBridge: archiveBridge,
      root: root,
      entry: entry,
    );
    return (reader: reader, password: null);
  } on ArchiveException catch (error) {
    if (error.kind == ArchiveErrorKind.encryptedPdfUnsupported) {
      return null;
    }
    if (error.kind != ArchiveErrorKind.encryptedArchive) rethrow;
  }

  final saved = existing != null
      ? await passwordStore?.getBookPassword(existing.id)
      : null;
  final candidates =
      passwordPool?.candidatesFor(
        fileName: entry.name,
        dirKey: dirKey,
        savedBookPassword: saved,
      ) ??
      <String>[
        if (saved != null && saved.isNotEmpty) saved,
        ...extractFilenamePasswordHints(entry.name),
      ];

  for (final pwd in candidates) {
    try {
      final reader = await openExternalEntryReaderForScan(
        bridge: bridge,
        pdfBridge: pdfBridge,
        archiveBridge: archiveBridge,
        root: root,
        entry: entry,
        password: pwd,
      );
      return (reader: reader, password: pwd);
    } on ArchiveException catch (error) {
      if (error.kind != ArchiveErrorKind.encryptedArchive) rethrow;
    }
  }
  return null;
}

Future<({String seriesId, String bookId})> _insertLazyExternalBook({
  required LocalCatalogDatabase db,
  required String bookId,
  required LocalBooksRow? existing,
  required ({
    String seriesTitle,
    String bookTitle,
    String number,
    double numberSort,
  })
  inferred,
  required String storageKind,
  required MountedExternalRoot root,
  required ExternalTreeEntry entry,
  required bool isCloudPlaceholder,
  required String Function(String prefix) nextId,
  required DateTime? nowOverride,
}) {
  return db.insertImportedLocalBook(
    LocalBookImportDraft(
      bookId: bookId,
      seriesIdOverride: existing?.seriesId,
      seriesTitle: inferred.seriesTitle,
      bookName: inferred.bookTitle,
      number: inferred.number,
      numberSort: inferred.numberSort,
      storageKind: storageKind,
      relativePath: entry.uri,
      sizeBytes: entry.sizeBytes,
      pages: const <ArchivePageEntry>[],
      mountRootId: root.id,
      sourceRelativePath: entry.relativePath,
      sourceModifiedMs: entry.lastModifiedMs,
      sourceEtag: entry.etag,
      isCloudPlaceholder: isCloudPlaceholder,
    ),
    generateSeriesId: () => nextId('s'),
    nowOverride: nowOverride,
  );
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

/// 清理完整扫描后已不存在于外部挂载目录的本地索引、关联阅读资产与封面缩略图，返回已移除条目列表。
Future<List<({String name, String relativePath})>> purgeMissingMountedBooks({
  required LocalCatalogDatabase db,
  required ProgressDatabase? progressDb,
  required LocalComicsStorage storage,
  required List<LocalBooksRow> existingRows,
  required Set<String> seenRelPaths,
}) async {
  final removed = <({String name, String relativePath})>[];
  for (final row in existingRows) {
    final rel = row.sourceRelativePath;
    if (rel == null || seenRelPaths.contains(rel)) continue;
    final deleted = await db.deleteLocalBookFromDb(row.id);
    if (deleted != null) {
      await progressDb?.purgeLocalBookAssets(deleted.deletedBookIds);
      await progressDb?.unpinLocalSeries(deleted.deletedSeriesIds);
      for (final cover in deleted.coverRelativePaths) {
        await tryDeleteExternalCoverThumb(storage, cover);
      }
    }
    removed.add((name: row.name, relativePath: rel));
  }
  if (removed.isNotEmpty) {
    await db.reclaimSpace();
  }
  return removed;
}
