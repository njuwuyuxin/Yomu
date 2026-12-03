import 'dart:io';

import 'package:yomu/src/data/logging/app_logger.dart';
import 'package:yomu/src/data/local/archive_password_store.dart';
import 'package:yomu/src/data/local/comic_reader_openers.dart';
import 'package:yomu/src/data/local/external_byte_source.dart';
import 'package:yomu/src/data/local/external_roots_dao.dart';
import 'package:yomu/src/data/local/local_comics_storage.dart';
import 'package:yomu/src/data/local/local_storage_kind.dart';
import 'package:yomu/src/data/local/local_catalog_database.dart';
import 'package:yomu/src/data/remote_mount/remote_staging_cache.dart';
import 'package:yomu_local_archive/yomu_local_archive.dart';
import 'package:yomu_platform/yomu_platform.dart';

export 'package:yomu/src/data/local/local_storage_kind.dart';

/// 统一的本机与外部原位漫画读取器工厂（P1-6 / ADR 0012）。
///
/// 阅读器打开整书与书架封面提取共用同一套分派逻辑，杜绝「能读不能出封面」或格式遗漏。
final class ComicReaderFactory {
  ComicReaderFactory({
    required LocalCatalogDatabase db,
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

  final LocalCatalogDatabase _db;
  final LocalComicsStorage _storage;
  final ExternalRootsBridge _externalRoots;
  final NativePdfBridge _pdfBridge;
  final NativeArchiveBridge _archiveBridge;
  final ArchivePasswordStore? _passwordStore;
  final RemoteStagingCache _stagingCache;

  /// 按 `row` 的存储格式与挂载位置打开对应 [ComicArchiveReader]。
  ///
  /// 传入 [passwordOverride] 时严格使用该密码校验（不回退词典），供交互式解锁弹窗预校验。
  Future<ComicArchiveReader> open(
    LocalBooksRow row, {
    List<ArchivePageEntry> entries = const <ArchivePageEntry>[],
    bool sniffDimensions = true,
    String? passwordOverride,
  }) async {
    final allowDict = passwordOverride == null;
    final password = passwordOverride ?? await _readSavedPassword(row.id);
    if (row.mountRootId != null) {
      return _openExternal(
        row,
        entries: entries,
        password: password,
        sniffDimensions: sniffDimensions,
        allowDictionaryFallback: allowDict,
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
      AppLogger.instance.warning(
        'ComicReaderFactory',
        'read password($bookId) failed',
        error: error,
      );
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
          throw ArchiveException.fileMissing('Missing folder: ${dir.path}');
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

      case LocalStorageKind.mobi:
      case LocalStorageKind.extMobi:
      case LocalStorageKind.safMobi:
      case LocalStorageKind.remoteMobi:
        final source = await FileByteSource.open(
          await _storage.resolveFile(row.relativePath),
        );
        return openComicArchive(source, sniffDimensions: sniffDimensions);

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
    required bool allowDictionaryFallback,
  }) async {
    final rootRow = await _db.mountedRootById(row.mountRootId!);
    final root = rootRow == null ? null : mountedRootFromRow(rootRow);

    if (row.isCloudPlaceholder) {
      await _externalRoots.triggerCloudDownload(row.relativePath, root: root);
      throw const ArchiveException(
        ArchiveErrorKind.cloudPlaceholderDownloading,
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
          entries: entries,
          sniffDimensions: sniffDimensions,
        );

      case LocalStorageKind.pdf:
      case LocalStorageKind.extPdf:
      case LocalStorageKind.safPdf:
      case LocalStorageKind.remotePdf:
        return openExternalPdfWithBackfill(
          db: _db,
          externalRoots: _externalRoots,
          stagingCache: _stagingCache,
          pdfBridge: _pdfBridge,
          passwordStore: _passwordStore,
          row: row,
          kind: kind,
          root: root,
          entries: entries,
          password: password,
          allowDictionaryFallback: allowDictionaryFallback,
        );

      case LocalStorageKind.cb7:
      case LocalStorageKind.cbr:
      case LocalStorageKind.extCb7:
      case LocalStorageKind.extCbr:
      case LocalStorageKind.remoteCb7:
      case LocalStorageKind.remoteCbr:
        return openExternalNativeArchiveWithBackfill(
          db: _db,
          externalRoots: _externalRoots,
          stagingCache: _stagingCache,
          archiveBridge: _archiveBridge,
          passwordStore: _passwordStore,
          row: row,
          kind: kind,
          root: root,
          entries: entries,
          password: password,
          sniffDimensions: sniffDimensions,
          allowDictionaryFallback: allowDictionaryFallback,
        );

      case LocalStorageKind.mobi:
      case LocalStorageKind.extMobi:
      case LocalStorageKind.safMobi:
      case LocalStorageKind.remoteMobi:
        final source = await _openExternalByteSource(
          row,
          kind: kind,
          root: root,
        );
        return openComicArchive(source, sniffDimensions: sniffDimensions);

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
        final reader = await openWithPasswordDictionaryFallback(
          bookId: row.id,
          savedPassword: password,
          passwordStore: _passwordStore,
          allowDictionaryFallback: allowDictionaryFallback,
          opener: (String? pwd) async {
            final source = await _openExternalByteSource(
              row,
              kind: kind,
              root: root,
            );
            return openZipOrArchiveReader(
              source,
              entries: entries,
              password: pwd,
              sniffDimensions: sniffDimensions,
            );
          },
        );
        await backfillLazyBookIfNeeded(
          db: _db,
          row: row,
          entries: entries,
          reader: reader,
        );
        return reader;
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
