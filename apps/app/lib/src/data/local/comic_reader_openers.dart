import 'dart:async';
import 'dart:io';

import 'package:yomu/src/data/local/archive_password_store.dart';
import 'package:yomu/src/data/local/external_folder_reader.dart';
import 'package:yomu/src/data/local/local_page_index_policy.dart';
import 'package:yomu/src/data/local/local_storage_kind.dart';
import 'package:yomu/src/data/local/native_archive_reader.dart';
import 'package:yomu/src/data/local/native_pdf_reader.dart';
import 'package:yomu/src/data/local/local_catalog_database.dart';
import 'package:yomu/src/data/remote_mount/remote_staging_cache.dart';
import 'package:yomu_local_archive/yomu_local_archive.dart';
import 'package:yomu_platform/yomu_platform.dart';

export 'package:yomu/src/data/local/local_page_index_policy.dart'
    show backfillLazyBookIfNeeded;

/// 解析本地或远程 PDF / CBR / CB7 的物理路径（远程文件透明流式暂存至 LRU 缓存区）。
Future<({String path, bool isStaged})> resolveExternalNativePath({
  required ExternalRootsBridge externalRoots,
  required RemoteStagingCache stagingCache,
  required LocalBooksRow row,
  required LocalStorageKind kind,
  required MountedExternalRoot? root,
  bool pinIfStaged = false,
}) async {
  if (!kind.isRemote || root == null) {
    return (path: row.relativePath, isStaged: false);
  }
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
    pin: pinIfStaged,
  );
  return (path: staged.path, isStaged: true);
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
///
/// 这里的错误必须**说清原因**：以前挂载根缺失时会退化成"相对路径目录"，
/// 用户只看到"内容不存在"（甚至更离谱的"已加密"）。现在：
/// - 页表是 `content://` / `smb://` / `http(s)://` 且挂载根缺失 → 明确要求重新挂载；
/// - 本地目录挂载用"挂载根 + 相对目录"拼出绝对路径；
/// - 页表为空（0 页占位）→ 直接报"没有图片页，重新扫描"，不再假装能打开。
Future<ComicArchiveReader> openExternalFolderOrBridgeReader({
  required ExternalRootsBridge bridge,
  required MountedExternalRoot? root,
  required LocalBooksRow row,
  required List<ArchivePageEntry> entries,
  required bool sniffDimensions,
}) async {
  if (entries.isNotEmpty) {
    final firstEntry = entries.first.entryName;
    if (_isExternalUri(firstEntry)) {
      if (root == null && !_isAbsoluteLocalPath(firstEntry)) {
        throw ArchiveException.mountUnavailable(
          'Mount root for ${row.relativePath} is missing',
        );
      }
      return ExternalFolderComicReader(
        bridge: bridge,
        root: root,
        pages: entries,
      );
    }
    if (root == null && !_isAbsoluteLocalPath(firstEntry)) {
      throw ArchiveException.mountUnavailable(
        'Mount root for ${row.relativePath} is missing',
      );
    }
  }

  final dir = _resolveExternalFolderDir(root: root, row: row);
  if (dir == null) {
    throw ArchiveException(
      ArchiveErrorKind.mountUnavailable,
      'Cannot resolve folder for ${row.relativePath}',
    );
  }
  if (entries.isEmpty && !_isAbsoluteLocalPath(dir.path)) {
    throw ArchiveException.mountUnavailable(
      'Mount root for ${row.relativePath} is missing',
    );
  }
  if (entries.isEmpty) {
    // 0 页占位（历史数据 / 只有 ComicInfo 的空目录）：重新扫描才能得到页表。
    return FolderComicReader.open(dir, sniffDimensions: sniffDimensions);
  }
  return openFolderComicReader(dir, entries, sniffDimensions: sniffDimensions);
}

bool _isExternalUri(String path) =>
    path.contains('://') || _isAbsoluteLocalPath(path);

bool _isAbsoluteLocalPath(String path) =>
    path.startsWith('/') || RegExp(r'^[A-Za-z]:[\\/]').hasMatch(path);

/// 解析外部散图文件夹的绝对目录：本地目录挂载 = 挂载根 + 相对目录。
Directory? _resolveExternalFolderDir({
  required MountedExternalRoot? root,
  required LocalBooksRow row,
}) {
  final rel = row.relativePath.replaceAll(r'\', '/');
  if (root == null) return Directory(row.relativePath);
  if (_isAbsoluteLocalPath(rel)) return Directory(rel);
  if (root.kind != ExternalRootKind.localDirectory) return null;
  final base = root.uriOrBookmark.replaceAll(r'\', '/');
  final normalizedBase = base.endsWith('/')
      ? base.substring(0, base.length - 1)
      : base;
  final cleanedRel = rel.startsWith('/') ? rel.substring(1) : rel;
  return Directory(
    cleanedRel.isEmpty ? normalizedBase : '$normalizedBase/$cleanedRel',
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
  FutureOr<void> Function()? onClose,
}) async {
  if (entries.isNotEmpty) {
    return NativePdfComicReader.fromIndexedPages(
      pdfBridge,
      path,
      entries,
      password: password,
      onClose: onClose,
    );
  }
  return NativePdfComicReader.open(
    pdfBridge,
    path,
    password: password,
    onClose: onClose,
  );
}

Future<ComicArchiveReader> openNativeArchiveComicReader(
  NativeArchiveBridge archiveBridge,
  String path, {
  required NativeArchiveFormat format,
  required List<ArchivePageEntry> entries,
  required String? password,
  required bool sniffFirstCoverDimensions,
  FutureOr<void> Function()? onClose,
}) async {
  if (entries.isNotEmpty) {
    return NativeArchiveComicReader.fromIndexedPages(
      archiveBridge,
      path,
      entries,
      format: format,
      isSolid: true,
      password: password,
      onClose: onClose,
    );
  }
  return NativeArchiveComicReader.open(
    archiveBridge,
    path,
    password: password,
    sniffFirstCoverDimensions: sniffFirstCoverDimensions,
    onClose: onClose,
  );
}

Future<ComicArchiveReader> openExternalPdfWithBackfill({
  required LocalCatalogDatabase db,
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
  final resolved = await resolveExternalNativePath(
    externalRoots: externalRoots,
    stagingCache: stagingCache,
    row: row,
    kind: kind,
    root: root,
    pinIfStaged: true,
  );
  final releasePin = resolved.isStaged
      ? () => stagingCache.unpin(resolved.path)
      : null;
  ComicArchiveReader? opened;
  try {
    final reader = await openWithPasswordDictionaryFallback(
      bookId: row.id,
      savedPassword: password,
      passwordStore: passwordStore,
      allowDictionaryFallback: allowDictionaryFallback,
      opener: (String? pwd) => openPdfComicReader(
        pdfBridge,
        resolved.path,
        entries,
        password: pwd,
        onClose: releasePin,
      ),
    );
    opened = reader;
    await backfillLazyBookIfNeeded(
      db: db,
      row: row,
      entries: entries,
      reader: reader,
    );
    return reader;
  } on Object {
    if (opened != null) {
      await opened.close();
    } else if (releasePin != null) {
      await releasePin();
    }
    rethrow;
  }
}

Future<ComicArchiveReader> openExternalNativeArchiveWithBackfill({
  required LocalCatalogDatabase db,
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
  final resolved = await resolveExternalNativePath(
    externalRoots: externalRoots,
    stagingCache: stagingCache,
    row: row,
    kind: kind,
    root: root,
    pinIfStaged: true,
  );
  final releasePin = resolved.isStaged
      ? () => stagingCache.unpin(resolved.path)
      : null;
  ComicArchiveReader? opened;
  try {
    final reader = await openWithPasswordDictionaryFallback(
      bookId: row.id,
      savedPassword: password,
      passwordStore: passwordStore,
      allowDictionaryFallback: allowDictionaryFallback,
      opener: (String? pwd) => openNativeArchiveComicReader(
        archiveBridge,
        resolved.path,
        format: nativeArchiveFormatOf(kind),
        entries: entries,
        password: pwd,
        sniffFirstCoverDimensions: sniffDimensions,
        onClose: releasePin,
      ),
    );
    opened = reader;
    await backfillLazyBookIfNeeded(
      db: db,
      row: row,
      entries: entries,
      reader: reader,
    );
    return reader;
  } on Object {
    if (opened != null) {
      await opened.close();
    } else if (releasePin != null) {
      await releasePin();
    }
    rethrow;
  }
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
