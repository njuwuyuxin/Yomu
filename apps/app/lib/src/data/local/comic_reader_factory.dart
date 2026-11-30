import 'dart:io';

import 'package:flutter/foundation.dart' show debugPrint;
import 'package:yomu/src/data/local/archive_password_store.dart';
import 'package:yomu/src/data/local/comic_reader_openers.dart';
import 'package:yomu/src/data/local/external_byte_source.dart';
import 'package:yomu/src/data/local/external_roots_dao.dart';
import 'package:yomu/src/data/local/local_comics_storage.dart';
import 'package:yomu/src/data/local/local_storage_kind.dart';
import 'package:yomu/src/data/progress/progress_database.dart';
import 'package:yomu/src/data/remote_mount/remote_staging_cache.dart';
import 'package:yomu_local_archive/yomu_local_archive.dart';
import 'package:yomu_platform/yomu_platform.dart';

export 'package:yomu/src/data/local/local_storage_kind.dart';

/// 统一的本机与外部原位漫画读取器工厂（P1-6 / ADR 0012）。
///
/// 阅读器打开整书与书架封面提取共用同一套分派逻辑，杜绝「能读不能出封面」或格式遗漏。
final class ComicReaderFactory {
  ComicReaderFactory({
    required ProgressDatabase db,
    required LocalComicsStorage storage,
    ExternalRootsBridge? externalRoots,
    NativePdfBridge? pdfBridge,
    NativeArchiveBridge? archiveBridge,
    ArchivePasswordStore? passwordStore,
    RemoteStagingCache? stagingCache,
  }) : _db = db,
       _storage = storage,
       _externalRoots = externalRoots ?? ChannelExternalRootsBridge(),
       _pdfBridge = pdfBridge ?? ChannelNativePdfBridge(),
       _archiveBridge = archiveBridge ?? ChannelNativeArchiveBridge(),
       _passwordStore = passwordStore,
       _stagingCache = stagingCache ?? RemoteStagingCache();

  final ProgressDatabase _db;
  final LocalComicsStorage _storage;
  final ExternalRootsBridge _externalRoots;
  final NativePdfBridge _pdfBridge;
  final NativeArchiveBridge _archiveBridge;
  final ArchivePasswordStore? _passwordStore;
  final RemoteStagingCache _stagingCache;

  /// 按 `row` 的存储格式与挂载位置打开对应 [ComicArchiveReader]。
  Future<ComicArchiveReader> open(
    LocalBooksRow row, {
    List<ArchivePageEntry> entries = const <ArchivePageEntry>[],
    bool sniffDimensions = true,
  }) async {
    final password = await _readSavedPassword(row.id);
    if (row.mountRootId != null) {
      return _openExternal(
        row,
        entries: entries,
        password: password,
        sniffDimensions: sniffDimensions,
      );
    }
    return _openManaged(
      row,
      entries: entries,
      password: password,
      sniffDimensions: sniffDimensions,
    );
  }

  Future<String?> _readSavedPassword(String bookId) async {
    final store = _passwordStore;
    if (store == null) return null;
    try {
      return await store.getBookPassword(bookId);
    } on Exception catch (error) {
      debugPrint('ComicReaderFactory: read password($bookId) failed: $error');
      return null;
    }
  }

  Future<ComicArchiveReader> _openManaged(
    LocalBooksRow row, {
    required List<ArchivePageEntry> entries,
    required String? password,
    required bool sniffDimensions,
  }) async {
    final kind = LocalStorageKind.parse(row.storageKind);
    switch (kind) {
      case LocalStorageKind.folder:
      case LocalStorageKind.extFolder:
      case LocalStorageKind.remoteFolder:
        final dir = await _storage.resolveDirectory(row.relativePath);
        if (!await dir.exists()) {
          throw const ArchiveException(
            ArchiveErrorKind.ioError,
            'Missing folder',
          );
        }
        return openFolderComicReader(
          dir,
          entries,
          sniffDimensions: sniffDimensions,
        );

      case LocalStorageKind.pdf:
      case LocalStorageKind.extPdf:
      case LocalStorageKind.safPdf:
      case LocalStorageKind.remotePdf:
        final file = await _storage.resolveFile(row.relativePath);
        return openPdfComicReader(
          _pdfBridge,
          file.path,
          entries,
          password: password,
        );

      case LocalStorageKind.cb7:
      case LocalStorageKind.cbr:
      case LocalStorageKind.extCb7:
      case LocalStorageKind.extCbr:
      case LocalStorageKind.remoteCb7:
      case LocalStorageKind.remoteCbr:
        final file = await _storage.resolveFile(row.relativePath);
        return openNativeArchiveComicReader(
          _archiveBridge,
          file.path,
          format: nativeArchiveFormatOf(kind),
          entries: entries,
          password: password,
          sniffFirstCoverDimensions: sniffDimensions,
        );

      case LocalStorageKind.tar:
      case LocalStorageKind.extTar:
      case LocalStorageKind.safTar:
      case LocalStorageKind.remoteTar:
        final source = await FileByteSource.open(
          await _storage.resolveFile(row.relativePath),
        );
        return openTarComicReader(
          source,
          entries,
          sniffDimensions: sniffDimensions,
        );

      case LocalStorageKind.zip:
      case LocalStorageKind.epub:
      case LocalStorageKind.extZip:
      case LocalStorageKind.extEpub:
      case LocalStorageKind.safZip:
      case LocalStorageKind.safEpub:
      case LocalStorageKind.remoteZip:
      case LocalStorageKind.remoteEpub:
        final source = await FileByteSource.open(
          await _storage.resolveFile(row.relativePath),
        );
        return openZipOrArchiveReader(
          source,
          entries: entries,
          password: password,
          sniffDimensions: sniffDimensions,
        );
    }
  }

  Future<ComicArchiveReader> _openExternal(
    LocalBooksRow row, {
    required List<ArchivePageEntry> entries,
    required String? password,
    required bool sniffDimensions,
  }) async {
    final rootRow = await _db.mountedRootById(row.mountRootId!);
    final root = rootRow == null ? null : mountedRootFromRow(rootRow);

    if (row.isCloudPlaceholder) {
      await _externalRoots.triggerCloudDownload(row.relativePath, root: root);
      throw const ArchiveException(
        ArchiveErrorKind.ioError,
        'Cloud placeholder is downloading; please retry shortly',
      );
    }

    final kind = LocalStorageKind.parse(row.storageKind);
    switch (kind) {
      case LocalStorageKind.folder:
      case LocalStorageKind.extFolder:
      case LocalStorageKind.remoteFolder:
        return openExternalFolderOrBridgeReader(
          bridge: _externalRoots,
          root: root,
          row: row,
          kind: kind,
          entries: entries,
          sniffDimensions: sniffDimensions,
        );

      case LocalStorageKind.pdf:
      case LocalStorageKind.extPdf:
      case LocalStorageKind.safPdf:
      case LocalStorageKind.remotePdf:
        final path = await resolveExternalNativePath(
          externalRoots: _externalRoots,
          stagingCache: _stagingCache,
          row: row,
          kind: kind,
          root: root,
        );
        final reader = await openPdfComicReader(
          _pdfBridge,
          path,
          entries,
          password: password,
        );
        await backfillLazyRemoteBookIfNeeded(
          db: _db,
          row: row,
          kind: kind,
          entries: entries,
          reader: reader,
        );
        return reader;

      case LocalStorageKind.cb7:
      case LocalStorageKind.cbr:
      case LocalStorageKind.extCb7:
      case LocalStorageKind.extCbr:
      case LocalStorageKind.remoteCb7:
      case LocalStorageKind.remoteCbr:
        final path = await resolveExternalNativePath(
          externalRoots: _externalRoots,
          stagingCache: _stagingCache,
          row: row,
          kind: kind,
          root: root,
        );
        final reader = await openNativeArchiveComicReader(
          _archiveBridge,
          path,
          format: nativeArchiveFormatOf(kind),
          entries: entries,
          password: password,
          sniffFirstCoverDimensions: sniffDimensions,
        );
        await backfillLazyRemoteBookIfNeeded(
          db: _db,
          row: row,
          kind: kind,
          entries: entries,
          reader: reader,
        );
        return reader;

      case LocalStorageKind.tar:
      case LocalStorageKind.extTar:
      case LocalStorageKind.safTar:
      case LocalStorageKind.remoteTar:
        final source = await _openExternalByteSource(
          row,
          kind: kind,
          root: root,
        );
        return openTarComicReader(
          source,
          entries,
          sniffDimensions: sniffDimensions,
        );

      case LocalStorageKind.zip:
      case LocalStorageKind.epub:
      case LocalStorageKind.extZip:
      case LocalStorageKind.extEpub:
      case LocalStorageKind.safZip:
      case LocalStorageKind.safEpub:
      case LocalStorageKind.remoteZip:
      case LocalStorageKind.remoteEpub:
        final source = await _openExternalByteSource(
          row,
          kind: kind,
          root: root,
        );
        return openZipOrArchiveReader(
          source,
          entries: entries,
          password: password,
          sniffDimensions: sniffDimensions,
        );
    }
  }

  Future<RandomAccessByteSource> _openExternalByteSource(
    LocalBooksRow row, {
    required LocalStorageKind kind,
    required MountedExternalRoot? root,
  }) async {
    final isRemote = kind.isRemote || (root?.kind.isRemote ?? false);
    final useBridge =
        isRemote ||
        kind.isSaf ||
        root?.kind == ExternalRootKind.androidSaf ||
        root?.kind == ExternalRootKind.iosBookmark;
    if (useBridge) {
      final raw = ExternalRangeByteSource(
        bridge: _externalRoots,
        uri: row.relativePath,
        root: root,
        knownLength: row.sizeBytes > 0 ? row.sizeBytes : null,
      );
      return isRemote
          ? BufferedRangeByteSource(
              raw,
              knownLength: row.sizeBytes > 0 ? row.sizeBytes : null,
            )
          : raw;
    }
    return FileByteSource.open(File(row.relativePath));
  }
}
