import 'package:drift/drift.dart';
import 'package:yomu/src/data/progress/progress_database.dart';
import 'package:yomu_domain/yomu_domain.dart';

/// [ProgressDatabase] 的置顶系列与阅读会话历史扩展（脱离 `part of`，独立维护）。
extension ProgressUserDao on ProgressDatabase {
  Future<List<String>> pinnedSeries(String serverId) async {
    final rows =
        await (select(pinnedSeriesRows)
              ..where((PinnedSeriesRows t) => t.serverId.equals(serverId))
              ..orderBy(<OrderClauseGenerator<PinnedSeriesRows>>[
                (PinnedSeriesRows t) => OrderingTerm(
                  expression: t.createdAt,
                  mode: OrderingMode.desc,
                ),
                (PinnedSeriesRows t) => OrderingTerm(expression: t.seriesId),
              ]))
            .get();
    return <String>[for (final row in rows) row.seriesId];
  }

  Stream<Set<TableUpdate>> pinnedSeriesUpdates() =>
      tableUpdates(TableUpdateQuery.onTable(pinnedSeriesRows));

  Future<void> setPinned({
    required String serverId,
    required String seriesId,
    required bool pinned,
  }) async {
    if (!pinned) {
      await (delete(pinnedSeriesRows)..where(
            (PinnedSeriesRows t) =>
                t.serverId.equals(serverId) & t.seriesId.equals(seriesId),
          ))
          .go();
      return;
    }
    await into(pinnedSeriesRows).insertOnConflictUpdate(
      PinnedSeriesRowsCompanion.insert(
        serverId: serverId,
        seriesId: seriesId,
        createdAt: DateTime.now().toUtc(),
      ),
    );
  }

  Future<void> replacePinnedSeries(
    String serverId,
    List<String> seriesIds,
  ) async {
    await transaction(() async {
      await (delete(
        pinnedSeriesRows,
      )..where((PinnedSeriesRows t) => t.serverId.equals(serverId))).go();
      final base = DateTime.now().toUtc();
      final unique = seriesIds.toSet().toList(growable: false);
      for (var i = 0; i < unique.length; i++) {
        await into(pinnedSeriesRows).insertOnConflictUpdate(
          PinnedSeriesRowsCompanion.insert(
            serverId: serverId,
            seriesId: unique[i],
            createdAt: base.subtract(Duration(seconds: i)),
          ),
        );
      }
    });
  }

  Future<int> addReadingSession({
    String scope = kLocalSourceKey,
    required String bookId,
    required String seriesId,
    required String bookName,
    required DateTime startedAt,
    required DateTime endedAt,
    required int durationMs,
    required int startPage,
    required int endPage,
    required bool completed,
  }) {
    final normalizedScope = scope.isEmpty ? kLocalSourceKey : scope;
    return into(readingSessions).insert(
      ReadingSessionsCompanion.insert(
        scope: Value<String>(normalizedScope),
        bookId: bookId,
        seriesId: seriesId,
        bookName: Value<String>(bookName),
        startedAt: startedAt,
        endedAt: endedAt,
        durationMs: durationMs,
        startPage: Value<int>(startPage),
        endPage: Value<int>(endPage),
        completed: Value<bool>(completed),
      ),
    );
  }

  Future<List<ReadingSession>> readingSessionList({
    String? scope,
    Set<String>? scopes,
    int limit = 200,
  }) {
    final query = select(readingSessions);
    if (scopes != null && scopes.isNotEmpty) {
      query.where((ReadingSessions t) => t.scope.isIn(scopes));
    } else if (scope != null && scope.isNotEmpty) {
      query.where((ReadingSessions t) => t.scope.equals(scope));
    }
    query
      ..orderBy(<OrderClauseGenerator<ReadingSessions>>[
        (ReadingSessions t) =>
            OrderingTerm(expression: t.startedAt, mode: OrderingMode.desc),
      ])
      ..limit(limit);
    return query.get();
  }

  Stream<Set<TableUpdate>> readingSessionsUpdates() =>
      tableUpdates(TableUpdateQuery.onTable(readingSessions));

  Future<void> deleteReadingSession(int id) => (delete(
    readingSessions,
  )..where((ReadingSessions t) => t.id.equals(id))).go();

  Future<void> deleteReadingSessions(Iterable<int> ids) {
    final list = ids.toSet().toList(growable: false);
    if (list.isEmpty) return Future<void>.value();
    return (delete(
      readingSessions,
    )..where((ReadingSessions t) => t.id.isIn(list))).go();
  }

  Future<void> clearReadingSessions({String? scope, Set<String>? scopes}) {
    final stmt = delete(readingSessions);
    if (scopes != null && scopes.isNotEmpty) {
      stmt.where((ReadingSessions t) => t.scope.isIn(scopes));
    } else if (scope != null && scope.isNotEmpty) {
      stmt.where((ReadingSessions t) => t.scope.equals(scope));
    }
    return stmt.go();
  }
}
