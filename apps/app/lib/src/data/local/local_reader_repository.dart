import 'dart:async';
import 'dart:collection';
import 'dart:typed_data';

import 'package:yomu/src/data/logging/app_logger.dart';
import 'package:yomu/src/data/byte_cache.dart';
import 'package:yomu/src/data/local/archive_page_dimension_sniffer.dart';
import 'package:yomu/src/data/local/archive_password_store.dart';
import 'package:yomu/src/data/local/comic_reader_factory.dart';
import 'package:yomu/src/data/local/local_catalog_database.dart';
import 'package:yomu/src/data/local/local_catalog_query_dao.dart';
import 'package:yomu/src/data/local/local_comics_storage.dart';
import 'package:yomu/src/data/local/local_failure_mapper.dart';
import 'package:yomu/src/data/local/local_page_index_policy.dart';
import 'package:yomu/src/data/local/native_pdf_reader.dart';
import 'package:yomu/src/data/local/tall_pdf_upgrade.dart';
import 'package:yomu/src/data/progress/progress_database.dart';
import 'package:yomu/src/data/reader_repository.dart';
import 'package:yomu/src/data/remote_mount/remote_page_disk_cache.dart';
import 'package:yomu/src/data/remote_mount/remote_staging_cache.dart';
import 'package:yomu/src/data/shelf_failure.dart';
import 'package:yomu_domain/yomu_domain.dart';
import 'package:yomu_local_archive/yomu_local_archive.dart';
import 'package:yomu_platform/yomu_platform.dart';

/// 本机漫画阅读器仓库：复用已打开的归档文件句柄与 64 页内存 [ByteLruCache]，单页随机提取。
/// 对网盘挂载书籍额外叠加可再生磁盘页缓存 [RemotePageDiskCache]。
final class LocalReaderRepository implements ReaderRepository {
  static const int defaultPageCacheCapacity = 64;
  static const int _maxOpenArchives = 4;

  LocalReaderRepository(
    this._db,
    this._storage, {
    ProgressDatabase? progressDb,
    int pageCacheCapacity = defaultPageCacheCapacity,
    ExternalRootsBridge? externalRoots,
    NativePdfBridge? pdfBridge,
    NativeArchiveBridge? archiveBridge,
    ArchivePasswordStore? passwordStore,
    RemotePageDiskCache? remotePageCache,
    RemoteStagingCache? stagingCache,
  }) : _progressDb = progressDb,
       _pages = ByteLruCache(capacity: pageCacheCapacity),
       _passwordStore = passwordStore,
       _remotePageCache = remotePageCache,
       _readerFactory = ComicReaderFactory(
         db: _db,
         storage: _storage,
         externalRoots: externalRoots,
         pdfBridge: pdfBridge,
         archiveBridge: archiveBridge,
         passwordStore: passwordStore,
         stagingCache: stagingCache,
       );

  final LocalCatalogDatabase _db;
  final ProgressDatabase? _progressDb;
  final LocalComicsStorage _storage;
  final ArchivePasswordStore? _passwordStore;
  final ComicReaderFactory _readerFactory;
  final RemotePageDiskCache? _remotePageCache;
  final ByteLruCache _pages;
  final BookPageDimensionCache _dimensionCache = BookPageDimensionCache();
  final Map<String, Future<Uint8List>> _inFlight =
      <String, Future<Uint8List>>{};
  final LinkedHashMap<String, Future<ComicArchiveReader>> _openReaders =
      LinkedHashMap<String, Future<ComicArchiveReader>>();

  Future<void> dispose() async {
    final futures = _openReaders.values.toList(growable: false);
    _openReaders.clear();
    for (final future in futures) {
      try {
        final reader = await future;
        await reader.close();
      } on Exception catch (error) {
        // 销毁阶段忽略底层关闭异常。
        AppLogger.instance.warning(
          'LocalReaderRepository',
          'dispose close failed',
          error: error,
        );
      }
    }
  }

  /// 删除或重导某本书前主动关闭其打开的文件句柄（Windows 下释放文件锁必需）。
  Future<void> closeBookHandle(String bookId) async {
    _dimensionCache.invalidate(bookId);
    final removed = _openReaders.remove(bookId);
    if (removed == null) return;
    try {
      final reader = await removed;
      await reader.close();
    } on Exception catch (error) {
      // 忽略已失效句柄。
      AppLogger.instance.warning(
        'LocalReaderRepository',
        'closeBookHandle($bookId) failed',
        error: error,
      );
    }
  }

  /// 先用候选密码校验能否打开加密漫画；校验通过后才持久化单书密码与常用词典并缓存句柄，失败返回 `false`。
  Future<bool> unlockWithPassword(
    String bookId,
    String password, {
    bool saveToDictionary = false,
  }) async {
    if (password.isEmpty) return false;
    final row = await _db.localBookRowById(bookId);
    if (row == null) throw const NotFoundFailure();

    await closeBookHandle(bookId);
    try {
      final reader = await _readerFactory.open(
        row,
        sniffDimensions: false,
        passwordOverride: password,
      );
      _openReaders[bookId] = Future<ComicArchiveReader>.value(reader);
      await _passwordStore?.saveBookPassword(bookId, password);
      if (saveToDictionary) {
        await _passwordStore?.addCommonPassword(password);
      }
      return true;
    } on ArchiveException catch (error) {
      if (error.kind == ArchiveErrorKind.encryptedArchive) {
        return false;
      }
      throw _shelfFailureForArchive(error, row);
    } on ExternalRootException catch (error) {
      throw shelfFailureFromExternalRoot(error);
    }
  }

  @override
  Future<Book?> book(String bookId) => _db.localBookById(
    bookId,
    loadProgress: _progressDb?.localReadProgressMap,
  );

  @override
  Future<List<PageInfo>> pages(String bookId) async {
    final bookRow = await _db.localBookRowById(bookId);
    if (bookRow == null) throw const NotFoundFailure();

    final isRemote = LocalStorageKind.parse(bookRow.storageKind).isRemote;
    final progressMap = await _progressDb?.localReadProgressMap(<String>[
      bookId,
    ]);
    final centerPage = progressMap?[bookId]?.page ?? 1;

    final indexed = await _db.localPagesForBook(bookId);
    if (indexed.isNotEmpty && !needsTallPdfSliceUpgrade(bookRow, indexed)) {
      final expanded = expandStoredLocalPages(indexed);
      final cache = _dimensionCache.cacheFor(
        bookId,
        modifiedMs: bookRow.sourceModifiedMs,
        pageCount: expanded.length,
      );
      final filled = await ArchivePageDimensionSniffer(
        readPageBytes: (int page) => pageImage(bookId, page),
        budget: isRemote
            ? ArchivePageDimensionSniffer.remoteWindowBudget
            : ArchivePageDimensionSniffer.defaultBudget,
        centerPage: centerPage,
        cachedDimensions: cache,
      ).fill(expanded);
      return archiveEntriesToPageInfos(filled);
    }

    try {
      final reader = await _acquireReader(bookId, bookRow);
      final cache = _dimensionCache.cacheFor(
        bookId,
        modifiedMs: bookRow.sourceModifiedMs,
        pageCount: reader.pages.length,
      );
      final fastSniffer = !isRemote && reader is FastPageDimensionSniffer
          ? reader as FastPageDimensionSniffer
          : null;
      final entries = await ArchivePageDimensionSniffer(
        readPageBytes: (int page) => pageImage(bookId, page),
        fastSniffPage: fastSniffer?.trySniffPageDimensionsFast,
        budget: isRemote
            ? ArchivePageDimensionSniffer.remoteWindowBudget
            : ArchivePageDimensionSniffer.defaultBudget,
        centerPage: centerPage,
        cachedDimensions: cache,
      ).fill(reader.pages);
      return archiveEntriesToPageInfos(entries);
    } on ArchiveException catch (e) {
      _openReaders.remove(bookId)?.ignore();
      throw _shelfFailureForArchive(e, bookRow);
    } on ExternalRootException catch (e) {
      _openReaders.remove(bookId)?.ignore();
      throw shelfFailureFromExternalRoot(e);
    }
  }

  @override
  Future<Uint8List> pageImage(String bookId, int page) {
    final key = '$bookId#$page';
    final cached = _pages.get(key);
    if (cached != null) return Future<Uint8List>.value(cached);
    return _inFlight[key] ??= _loadAndCachePage(key, bookId, page);
  }

  @override
  Uint8List? cachedPageImage(String bookId, int page) =>
      _pages.peek('$bookId#$page');

  @override
  Future<Uint8List> pageThumbnail(String bookId, int page) async {
    final thumbKey = '$bookId#$page#thumb';
    final cached = _pages.get(thumbKey) ?? _pages.peek('$bookId#$page');
    if (cached != null) return cached;
    final bookRow = await _db.localBookRowById(bookId);
    if (bookRow != null && LocalStorageKind.parse(bookRow.storageKind).isPdf) {
      final reader = await _acquireReader(bookId, bookRow);
      if (reader is NativePdfComicReader) {
        final bytes = await reader.renderAtWidth(
          page,
          targetWidthPx: NativePdfComicReader.defaultThumbnailWidthPx,
        );
        _pages.put(thumbKey, bytes);
        return bytes;
      }
    }
    return pageImage(bookId, page);
  }

  /// PDF 缩放高清重绘接口（LMB-11）：按目标像素宽度重新光栅化当前页。
  Future<Uint8List?> renderHighResPage(
    String bookId,
    int page, {
    int targetWidthPx = NativePdfComicReader.defaultZoomHdWidthPx,
  }) async {
    final bookRow = await _db.localBookRowById(bookId);
    if (bookRow == null) return null;
    final reader = await _acquireReader(bookId, bookRow);
    if (reader is! NativePdfComicReader) return null;
    return reader.renderAtWidth(page, targetWidthPx: targetWidthPx);
  }

  @override
  Uint8List? cachedPageThumbnail(String bookId, int page) =>
      _pages.peek('$bookId#$page');

  Future<Uint8List> _loadAndCachePage(
    String key,
    String bookId,
    int page,
  ) async {
    LocalBooksRow? bookRow;
    try {
      bookRow = await _db.localBookRowById(bookId);
      if (bookRow == null) throw const FileMissingFailure();
      final kind = LocalStorageKind.parse(bookRow.storageKind);
      final rootId = bookRow.mountRootId;
      final diskCache = _remotePageCache;
      if (kind.isRemote && rootId != null && diskCache != null) {
        final diskHit = await diskCache.read(rootId, bookId, page);
        if (diskHit != null && diskHit.isNotEmpty) {
          _pages.put(key, diskHit);
          _dimensionCache.recordFromBytes(bookId, page, diskHit);
          return diskHit;
        }
      }
      final reader = await _acquireReader(bookId, bookRow);
      final bytes = await reader.readPage(page);
      _pages.put(key, bytes);
      _dimensionCache.recordFromBytes(bookId, page, bytes);
      if (kind.isRemote && rootId != null && diskCache != null) {
        unawaited(
          diskCache.write(rootId, bookId, page, bytes).catchError((
            Object error,
          ) {
            AppLogger.instance.warning(
              'LocalReaderRepository',
              'disk cache write($bookId#$page) failed',
              error: error,
            );
          }),
        );
      }
      return bytes;
    } on ShelfFailure {
      rethrow;
    } on ArchiveException catch (e) {
      _openReaders.remove(bookId)?.ignore();
      throw _shelfFailureForArchive(e, bookRow);
    } on ExternalRootException catch (e) {
      _openReaders.remove(bookId)?.ignore();
      throw shelfFailureFromExternalRoot(e);
    } finally {
      _inFlight.remove(key)?.ignore();
    }
  }

  Future<ComicArchiveReader> _acquireReader(String bookId, LocalBooksRow row) {
    final existing = _openReaders.remove(bookId);
    if (existing != null) {
      _openReaders[bookId] = existing;
      return existing;
    }

    while (_openReaders.length >= _maxOpenArchives) {
      final oldestKey = _openReaders.keys.first;
      final evicted = _openReaders.remove(oldestKey);
      if (evicted != null) {
        unawaited(
          evicted.then((r) => r.close()).catchError((Object error) {
            AppLogger.instance.warning(
              'LocalReaderRepository',
              'close($oldestKey) failed',
              error: error,
            );
          }),
        );
      }
    }

    final created = _openArchiveReader(bookId, row);
    _openReaders[bookId] = created;
    return created;
  }

  Future<ComicArchiveReader> _openArchiveReader(
    String bookId,
    LocalBooksRow row,
  ) async {
    final indexedRows = await _db.localPagesForBook(bookId);
    final upgrading = needsTallPdfSliceUpgrade(row, indexedRows);
    final entries = upgrading
        ? const <ArchivePageEntry>[]
        : localPageRowsToArchiveEntries(indexedRows);
    final reader = await _readerFactory.open(
      row,
      entries: entries,
      sniffDimensions: false,
    );
    if (upgrading && reader is NativePdfComicReader) {
      await persistUpgradedTallPdfBook(
        db: _db,
        progressDb: _progressDb,
        storage: _storage,
        bookRow: row,
        reader: reader,
      );
    }
    return reader;
  }
}

/// 按书籍所在位置翻译归档异常：网盘/远端挂载的 `ioError` 是"挂载掉线"，
/// 受管沙盒的 `ioError` 是"文件不在了"，两者给用户的动作完全不同。
ShelfFailure _shelfFailureForArchive(
  ArchiveException error,
  LocalBooksRow? row,
) {
  final storageKind = row == null
      ? null
      : LocalStorageKind.parse(row.storageKind);
  final ioFailure = storageKind != null && storageKind.isRemote
      ? const MountUnavailableFailure()
      : const FileMissingFailure();
  return shelfFailureFromArchive(error, ioFailure: ioFailure);
}
