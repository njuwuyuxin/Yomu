import 'package:drift/drift.dart';
import 'package:yomu/src/data/progress/progress_database.dart';
import 'package:yomu_domain/yomu_domain.dart';

/// 通用页级书签 DAO（具名黑盒类，显式持有 [ProgressDatabase]，仅访问 `page_bookmarks_rows`）。
final class BookmarksDao {
  const BookmarksDao(this._db);

  final ProgressDatabase _db;

  /// 读取某本书的页级书签列表（按页码升序）。
  Future<List<PageBookmark>> pageBookmarks({
    required String scope,
    required String bookId,
  }) async {
    final rows =
        await (_db.select(_db.pageBookmarksRows)
              ..where((t) => t.scope.equals(scope) & t.bookId.equals(bookId))
              ..orderBy(<OrderClauseGenerator<PageBookmarksRows>>[
                (t) => OrderingTerm(expression: t.page),
              ]))
            .get();
    return <PageBookmark>[
      for (final r in rows)
        PageBookmark(
          scope: r.scope,
          bookId: r.bookId,
          page: r.page,
          note: r.note,
          createdAt: r.createdAt,
        ),
    ];
  }

  /// 切换某页的书签状态；返回切换后是否已添加（`true` 新增，`false` 移除）。
  Future<bool> togglePageBookmark({
    required String scope,
    required String bookId,
    required int page,
    String note = '',
    DateTime? nowOverride,
  }) async {
    final existing =
        await (_db.select(_db.pageBookmarksRows)..where(
              (t) =>
                  t.scope.equals(scope) &
                  t.bookId.equals(bookId) &
                  t.page.equals(page),
            ))
            .getSingleOrNull();
    if (existing != null) {
      await removePageBookmark(scope: scope, bookId: bookId, page: page);
      return false;
    }
    await _db
        .into(_db.pageBookmarksRows)
        .insertOnConflictUpdate(
          PageBookmarksRowsCompanion.insert(
            scope: Value<String>(scope),
            bookId: bookId,
            page: page,
            note: Value<String>(note),
            createdAt: (nowOverride ?? DateTime.now()).toUtc(),
          ),
        );
    return true;
  }

  Future<void> removePageBookmark({
    required String scope,
    required String bookId,
    required int page,
  }) =>
      (_db.delete(_db.pageBookmarksRows)..where(
            (t) =>
                t.scope.equals(scope) &
                t.bookId.equals(bookId) &
                t.page.equals(page),
          ))
          .go();

  Stream<Set<TableUpdate>> pageBookmarksUpdates() =>
      _db.tableUpdates(TableUpdateQuery.onTable(_db.pageBookmarksRows));
}
