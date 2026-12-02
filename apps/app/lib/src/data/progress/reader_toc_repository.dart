import 'package:yomu/src/data/local/local_catalog_database.dart';
import 'package:yomu/src/data/local/local_catalog_query_dao.dart';
import 'package:yomu/src/data/progress/bookmarks_dao.dart';
import 'package:yomu/src/data/progress/progress_database.dart';
import 'package:yomu_domain/yomu_domain.dart';

/// 阅读器目录（本机书内部章节）与通用页级书签仓储。
final class ReaderTocRepository {
  ReaderTocRepository({
    required LocalCatalogDatabase catalogDb,
    required ProgressDatabase progressDb,
  }) : _catalogDb = catalogDb,
       _bookmarks = BookmarksDao(progressDb);

  final LocalCatalogDatabase _catalogDb;
  final BookmarksDao _bookmarks;

  /// 读取本机书内部章节目录（来自编目库 `LocalCatalogDatabase`）。
  Future<List<BookChapter>> bookChapters(String bookId) =>
      _catalogDb.bookChapters(bookId);

  /// 实时订阅指定书籍的页级书签列表（来自用户资产库 `ProgressDatabase`）。
  Stream<List<PageBookmark>> watchBookmarks({
    required String scope,
    required String bookId,
  }) async* {
    yield await _bookmarks.pageBookmarks(scope: scope, bookId: bookId);
    await for (final _ in _bookmarks.pageBookmarksUpdates()) {
      yield await _bookmarks.pageBookmarks(scope: scope, bookId: bookId);
    }
  }

  Future<bool> toggleBookmark({
    required String scope,
    required String bookId,
    required int page,
    String note = '',
  }) => _bookmarks.togglePageBookmark(
    scope: scope,
    bookId: bookId,
    page: page,
    note: note,
  );

  Future<void> removeBookmark({
    required String scope,
    required String bookId,
    required int page,
  }) => _bookmarks.removePageBookmark(scope: scope, bookId: bookId, page: page);
}
