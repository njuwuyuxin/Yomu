import 'package:yomu/src/data/cache/http_cache_database.dart';
import 'package:yomu/src/data/download/download_queue_persistence.dart';
import 'package:yomu/src/data/download/downloaded_book_record.dart';

export 'package:yomu/src/data/cache/http_cache_database.dart'
    show CacheUsage, DownloadQueueEntry, DownloadedBook;

/// 离线下载记录与队列持久化仓储（隔离 `HttpCacheDatabase`，Provider 层不直连缓存库）。
final class DownloadsStore {
  DownloadsStore(this._db) : queue = DownloadQueuePersistence(_db);

  final HttpCacheDatabase _db;
  final DownloadQueuePersistence queue;

  Stream<void> watchDownloadedBooksUpdates() =>
      _db.downloadedBooksUpdates().map((_) {});

  Future<CacheUsage> downloadsUsage({required String scope}) =>
      _db.downloadsUsage(scope: scope);

  Future<List<DownloadedBookRecord>> downloadedBooks({
    required String scope,
  }) async {
    final rows = await _db.downloads(scope: scope);
    return <DownloadedBookRecord>[
      for (final row in rows)
        DownloadedBookRecord(
          scope: row.scope,
          bookId: row.bookId,
          seriesId: row.seriesId,
          bookName: row.bookName,
          pageCount: row.pageCount,
          bytes: row.bytes,
          savedAt: row.savedAt,
        ),
    ];
  }

  Future<List<DownloadQueueEntry>> downloadQueue({required String scope}) =>
      _db.downloadQueue(scope: scope);
}
