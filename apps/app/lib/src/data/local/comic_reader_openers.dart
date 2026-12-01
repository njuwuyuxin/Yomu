import 'dart:io';

import 'package:yomu/src/data/local/archive_password_store.dart';
import 'package:yomu/src/data/local/external_folder_reader.dart';
import 'package:yomu/src/data/local/local_catalog_write_dao.dart';
import 'package:yomu/src/data/local/local_storage_kind.dart';
import 'package:yomu/src/data/local/native_archive_reader.dart';
import 'package:yomu/src/data/local/native_pdf_reader.dart';
import 'package:yomu/src/data/local/tall_pdf_upgrade.dart';
import 'package:yomu/src/data/progress/progress_database.dart';
import 'package:yomu/src/data/remote_mount/remote_staging_cache.dart';
import 'package:yomu_local_archive/yomu_local_archive.dart';
import 'package:yomu_platform/yomu_platform.dart';

/// 解析本地或远程 PDF / CBR / CB7 的物理路径（远程文件透明流式暂存至 LRU 缓存区）。
Future<String> resolveExternalNativePath({
  required ExternalRootsBridge externalRoots,
  required RemoteStagingCache stagingCache,
  required LocalBooksRow row,
  required LocalStorageKind kind,
  required MountedExternalRoot? root,
}) async {
  if (!kind.isRemote || root == null) return row.relativePath;
  final ext = switch (kind) {
    LocalStorageKind.remotePdf => 'pdf',
    LocalStorageKind.remoteCb7 => 'cb7',
    LocalStorageKind.remoteCbr => 'cbr',
    _ => 'bin',
  };
  final staged = await stagingCache.ensureStaged(
    bridge: externalRoots,
    root: root,
    bookId: row.id,
    remoteUri: row.relativePath,
    extension: ext,
    knownSizeBytes: row.sizeBytes > 0 ? row.sizeBytes : null,
  );
  return staged.path;
}

/// 惰性索引或加密锁定的书籍首次成功打开后，回填页表与章节目录。
Future<void> backfillLazyBookIfNeeded({
  required ProgressDatabase db,
  required LocalBooksRow row,
  required List<ArchivePageEntry> entries,
  required ComicArchiveReader reader,
}) async {
  if (entries.isEmpty && row.pagesCount == 0 && reader.pages.isNotEmpty) {
    await db.backfillLocalBookPagesAndChapters(
      bookId: row.id,
      pages: reader.pages,
      chapters: reader.chapters,
    );
    if (reader is NativePdfComicReader && reader.hasTallSlices) {
      await upgradeSeriesDirectionToWebtoonIfUnknown(db, row.seriesId);
    }
  }
}

/// 尝试使用已存密码打开；遇到加密错误时按需静默回退尝试常用密码词典，命中后按 `bookId` 持久记忆。
Future<ComicArchiveReader> openWithPasswordDictionaryFallback({
  required String bookId,
  required String? savedPassword,
  required ArchivePasswordStore? passwordStore,
  required Future<ComicArchiveReader> Function(String? password) opener,
  bool allowDictionaryFallback = true,
}) async {
  try {
    return await opener(savedPassword);
  } on ArchiveException catch (error) {
    if (!allowDictionaryFallback ||
        error.kind != ArchiveErrorKind.encryptedArchive) {
      rethrow;
    }
  }

  final store = passwordStore;
  if (store == null) {
    throw const ArchiveException(
      ArchiveErrorKind.encryptedArchive,
      'Password required',
    );
  }
  final dict = await store.loadCommonPasswords();
  for (final candidate in dict) {
    if (candidate.isEmpty || candidate == savedPassword) continue;
    try {
      final reader = await opener(candidate);
      await store.saveBookPassword(bookId, candidate);
      return reader;
    } on ArchiveException catch (error) {
      if (error.kind != ArchiveErrorKind.encryptedArchive) rethrow;
    }
  }
  throw const ArchiveException(
    ArchiveErrorKind.encryptedArchive,
    'Password required',
  );
}

NativeArchiveFormat nativeArchiveFormatOf(LocalStorageKind kind) =>
    (kind == LocalStorageKind.cb7 ||
        kind == LocalStorageKind.extCb7 ||
        kind == LocalStorageKind.remoteCb7)
    ? NativeArchiveFormat.sevenZip
    : NativeArchiveFormat.rar4;

Future<ComicArchiveReader> openFolderComicReader(
  Directory dir,
  List<ArchivePageEntry> entries, {
  required bool sniffDimensions,
}) async => entries.isNotEmpty
    ? FolderComicReader.fromIndexedPages(dir, entries)
    : FolderComicReader.open(dir, sniffDimensions: sniffDimensions);

/// 打开外部散图文件夹：远程或带绝对 URI 页表的目录走 [ExternalFolderComicReader]。
Future<ComicArchiveReader> openExternalFolderOrBridgeReader({
  required ExternalRootsBridge bridge,
  required MountedExternalRoot? root,
  required LocalBooksRow row,
  required LocalStorageKind kind,
  required List<ArchivePageEntry> entries,
  required bool sniffDimensions,
}) async {
  final useBridgeFolder =
      entries.isNotEmpty &&
      (kind == LocalStorageKind.remoteFolder ||
          (root != null &&
              (root.kind.isRemote ||
                  entries.first.entryName.contains('://') ||
                  entries.first.entryName.startsWith('/') ||
                  entries.first.entryName.contains(r':\'))));
  if (useBridgeFolder) {
    return ExternalFolderComicReader(
      bridge: bridge,
      root: root,
      pages: entries,
    );
  }
  return openFolderComicReader(
    Directory(row.relativePath),
    entries,
    sniffDimensions: sniffDimensions,
  );
}

Future<ComicArchiveReader> openTarComicReader(
  RandomAccessByteSource source,
  List<ArchivePageEntry> entries, {
  required bool sniffDimensions,
}) async => entries.isNotEmpty
    ? TarComicReader.fromIndexedPages(source, entries)
    : TarComicReader.open(source, sniffDimensions: sniffDimensions);

Future<ComicArchiveReader> openPdfComicReader(
  NativePdfBridge pdfBridge,
  String path,
  List<ArchivePageEntry> entries, {
  required String? password,
}) async {
  if (entries.isNotEmpty) {
    return NativePdfComicReader.fromIndexedPages(
      pdfBridge,
      path,
      entries,
      password: password,
    );
  }
  return NativePdfComicReader.open(pdfBridge, path, password: password);
}

Future<ComicArchiveReader> openNativeArchiveComicReader(
  NativeArchiveBridge archiveBridge,
  String path, {
  required NativeArchiveFormat format,
  required List<ArchivePageEntry> entries,
  required String? password,
  required bool sniffFirstCoverDimensions,
}) async {
  if (entries.isNotEmpty) {
    return NativeArchiveComicReader.fromIndexedPages(
      archiveBridge,
      path,
      entries,
      format: format,
      isSolid: true,
      password: password,
    );
  }
  return NativeArchiveComicReader.open(
    archiveBridge,
    path,
    password: password,
    sniffFirstCoverDimensions: sniffFirstCoverDimensions,
  );
}

Future<ComicArchiveReader> openExternalPdfWithBackfill({
  required ProgressDatabase db,
  required ExternalRootsBridge externalRoots,
  required RemoteStagingCache stagingCache,
  required NativePdfBridge pdfBridge,
  required ArchivePasswordStore? passwordStore,
  required LocalBooksRow row,
  required LocalStorageKind kind,
  required MountedExternalRoot? root,
  required List<ArchivePageEntry> entries,
  required String? password,
  bool allowDictionaryFallback = true,
}) async {
  final path = await resolveExternalNativePath(
    externalRoots: externalRoots,
    stagingCache: stagingCache,
    row: row,
    kind: kind,
    root: root,
  );
  final reader = await openWithPasswordDictionaryFallback(
    bookId: row.id,
    savedPassword: password,
    passwordStore: passwordStore,
    allowDictionaryFallback: allowDictionaryFallback,
    opener: (String? pwd) =>
        openPdfComicReader(pdfBridge, path, entries, password: pwd),
  );
  await backfillLazyBookIfNeeded(
    db: db,
    row: row,
    entries: entries,
    reader: reader,
  );
  return reader;
}

Future<ComicArchiveReader> openExternalNativeArchiveWithBackfill({
  required ProgressDatabase db,
  required ExternalRootsBridge externalRoots,
  required RemoteStagingCache stagingCache,
  required NativeArchiveBridge archiveBridge,
  required ArchivePasswordStore? passwordStore,
  required LocalBooksRow row,
  required LocalStorageKind kind,
  required MountedExternalRoot? root,
  required List<ArchivePageEntry> entries,
  required String? password,
  required bool sniffDimensions,
  bool allowDictionaryFallback = true,
}) async {
  final path = await resolveExternalNativePath(
    externalRoots: externalRoots,
    stagingCache: stagingCache,
    row: row,
    kind: kind,
    root: root,
  );
  final reader = await openWithPasswordDictionaryFallback(
    bookId: row.id,
    savedPassword: password,
    passwordStore: passwordStore,
    allowDictionaryFallback: allowDictionaryFallback,
    opener: (String? pwd) => openNativeArchiveComicReader(
      archiveBridge,
      path,
      format: nativeArchiveFormatOf(kind),
      entries: entries,
      password: pwd,
      sniffFirstCoverDimensions: sniffDimensions,
    ),
  );
  await backfillLazyBookIfNeeded(
    db: db,
    row: row,
    entries: entries,
    reader: reader,
  );
  return reader;
}

Future<ComicArchiveReader> openZipOrArchiveReader(
  RandomAccessByteSource source, {
  required List<ArchivePageEntry> entries,
  required String? password,
  required bool sniffDimensions,
}) async {
  if (password != null && password.isNotEmpty) {
    return ZipComicReader.open(
      source,
      sniffDimensions: false,
      password: password,
    );
  }
  if (entries.isNotEmpty) {
    return ZipComicReader.fromIndexedPages(source, entries);
  }
  return openComicArchive(source, sniffDimensions: sniffDimensions);
}
