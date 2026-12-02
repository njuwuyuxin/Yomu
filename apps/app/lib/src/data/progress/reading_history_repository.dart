import 'package:yomu/src/data/local/local_catalog_database.dart';
import 'package:yomu/src/data/local/local_catalog_query_dao.dart';
import 'package:yomu/src/data/progress/progress_database.dart';
import 'package:yomu/src/data/reading_session_tracker.dart';

export 'package:yomu/src/data/progress/progress_database.dart'
    show ReadingSession;

/// 阅读历史与本机书存在性校验仓储（隔离 `ProgressDatabase` 与 `LocalCatalogDatabase`）。
final class ReadingHistoryRepository {
  const ReadingHistoryRepository({
    required ProgressDatabase progressDb,
    required LocalCatalogDatabase catalogDb,
  }) : _progressDb = progressDb,
       _catalogDb = catalogDb;

  final ProgressDatabase _progressDb;
  final LocalCatalogDatabase _catalogDb;

  Stream<void> watchSessionsUpdates() =>
      _progressDb.readingSessionsUpdates().map((_) {});

  Future<List<ReadingSession>> listSessions({Set<String>? scopes}) =>
      _progressDb.readingSessionList(scopes: scopes);

  Stream<void> watchLocalBooksUpdates() =>
      _catalogDb.localBooksUpdates().map((_) {});

  Future<Set<String>> existingLocalBookIds() =>
      _catalogDb.existingLocalBookIds();

  Future<void> deleteSession(int id) => _progressDb.deleteReadingSession(id);

  Future<void> deleteSessions(Iterable<int> ids) =>
      _progressDb.deleteReadingSessions(ids);

  Future<void> clearSessions({Set<String>? scopes}) =>
      _progressDb.clearReadingSessions(scopes: scopes);

  Future<int> recordSession(
    ReadingSessionDraft draft, {
    required String scope,
  }) {
    return _progressDb.addReadingSession(
      scope: scope,
      bookId: draft.bookId,
      seriesId: draft.seriesId,
      bookName: draft.bookName,
      startedAt: draft.startedAt,
      endedAt: draft.endedAt,
      durationMs: draft.duration.inMilliseconds,
      startPage: draft.startPage,
      endPage: draft.endPage,
      completed: draft.completed,
    );
  }
}
