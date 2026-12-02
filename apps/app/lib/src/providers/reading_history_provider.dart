import 'package:yomu/src/data/logging/app_logger.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:yomu/src/data/progress/reading_history_repository.dart';
import 'package:yomu/src/data/reading_session_tracker.dart';
import 'package:yomu/src/providers/source_registry_provider.dart';
import 'package:yomu_domain/yomu_domain.dart';

export 'package:yomu/src/data/progress/reading_history_repository.dart'
    show ReadingSession;

/// 归一化单条阅读会话的内容源分区键（兼容历史空键，UI 不直接探测 `kLocalSourceKey`）。
String resolvedSessionScope(ReadingSession session) =>
    normalizeLegacySourceKey(session.scope);

/// 阅读历史视图快照（将「是否含本机记录 / 已移除条目识别」留在 Provider 层，UI 不碰源类型判断，P1-5）。
final class ReadingHistorySnapshot {
  const ReadingHistorySnapshot({
    required this.sessions,
    required this.removedIds,
    required this.removedBooks,
  });

  final List<ReadingSession> sessions;
  final List<int> removedIds;

  /// 已从所属源移除的 `(scope, bookId)` 键集合（与具体来源类型解耦）。
  final Set<({String scope, String bookId})> removedBooks;
}

Set<String> _readingSessionScopes(SourceRegistry registry) => <String>{
  kLocalSourceKey,
  for (final source in registry.sources)
    if (source.sourceKey.isNotEmpty) source.sourceKey,
};

/// 最近阅读会话（ADR 0008 全局汇总口径：遍历 [SourceRegistry.sources] 汇聚本机与全部已配置远程源）。
final FutureProvider<List<ReadingSession>> readingSessionsProvider =
    FutureProvider<List<ReadingSession>>((Ref ref) {
      final registry = ref.watch(sourceRegistryProvider);
      final scopes = _readingSessionScopes(registry);
      final repo = ref.watch(readingHistoryRepositoryProvider);
      final sub = repo.watchSessionsUpdates().listen(
        (_) => ref.invalidateSelf(),
      );
      ref.onDispose(sub.cancel);
      return repo.listSessions(scopes: scopes);
    });

/// 当前本机书库中仍然存在的书籍 ID 集合（随编目库变更自动刷新）。
final FutureProvider<Set<String>> existingLocalBookIdsProvider =
    FutureProvider<Set<String>>((Ref ref) {
      final repo = ref.watch(readingHistoryRepositoryProvider);
      final sub = repo.watchLocalBooksUpdates().listen(
        (_) => ref.invalidateSelf(),
      );
      ref.onDispose(sub.cancel);
      return repo.existingLocalBookIds();
    });

/// 判断一条阅读会话是否指向已从本机书库移除的书籍。
bool isRemovedLocalSession(
  ReadingSession session,
  Set<String>? existingLocalBookIds,
) {
  if (existingLocalBookIds == null) return false;
  if (!isLocalSourceKey(session.scope)) return false;
  return !existingLocalBookIds.contains(session.bookId);
}

/// 供历史页与统计页消费的已解析阅读历史快照（隐藏本机书 ID 懒查询与源类型判断）。
final Provider<ReadingHistorySnapshot> readingHistorySnapshotProvider =
    Provider<ReadingHistorySnapshot>((Ref ref) {
      final sessions =
          ref.watch(readingSessionsProvider).value ?? const <ReadingSession>[];
      final hasLocal = sessions.any(
        (ReadingSession session) => isLocalSourceKey(session.scope),
      );
      final existingLocalIds = hasLocal
          ? ref.watch(existingLocalBookIdsProvider).value
          : null;
      final removedIds = <int>[];
      final removedBooks = <({String scope, String bookId})>{};
      for (final session in sessions) {
        if (isRemovedLocalSession(session, existingLocalIds)) {
          removedIds.add(session.id);
          removedBooks.add((
            scope: resolvedSessionScope(session),
            bookId: session.bookId,
          ));
        }
      }
      return ReadingHistorySnapshot(
        sessions: sessions,
        removedIds: removedIds,
        removedBooks: Set<({String scope, String bookId})>.unmodifiable(
          removedBooks,
        ),
      );
    });

/// 「最近阅读」横滑条去重列表（最多 8 本；自动过滤已删本机书与等待本机索引就绪的瞬态帧）。
final Provider<List<ReadingSession>>
recentHistoryBooksProvider = Provider<List<ReadingSession>>((Ref ref) {
  final sessions = ref.watch(readingSessionsProvider).value;
  if (sessions == null || sessions.isEmpty) {
    return const <ReadingSession>[];
  }
  final hasLocal = sessions.any(
    (ReadingSession session) => isLocalSourceKey(session.scope),
  );
  final localAsync = hasLocal ? ref.watch(existingLocalBookIdsProvider) : null;
  final existingLocalIds = localAsync?.value;
  final waitingLocalIds =
      hasLocal && existingLocalIds == null && !(localAsync?.hasError ?? true);

  final seen = <String>{};
  final books = <ReadingSession>[];
  for (final session in sessions) {
    if (isLocalSourceKey(session.scope) && waitingLocalIds) continue;
    if (isRemovedLocalSession(session, existingLocalIds)) continue;
    if (!seen.add('${session.scope}|${session.bookId}')) continue;
    books.add(session);
    if (books.length >= 8) break;
  }
  return books;
});

/// 写入一次阅读会话（HIS-01；写入/删除后经仓储流自动通知所有监听页）。
final Provider<ReadingSessionRecorder> readingSessionRecorderProvider =
    Provider<ReadingSessionRecorder>((Ref ref) {
      return ReadingSessionRecorder(ref);
    });

class ReadingSessionRecorder {
  ReadingSessionRecorder(this._ref);

  final Ref _ref;

  Future<void> delete(int id) async {
    try {
      await _ref.read(readingHistoryRepositoryProvider).deleteSession(id);
    } on Exception catch (error) {
      AppLogger.instance.warning(
        'ReadingSessionRecorder',
        'delete($id) failed',
        error: error,
      );
    }
  }

  Future<void> deleteMany(Iterable<int> ids) async {
    try {
      await _ref.read(readingHistoryRepositoryProvider).deleteSessions(ids);
    } on Exception catch (error) {
      AppLogger.instance.warning(
        'ReadingSessionRecorder',
        'deleteMany failed',
        error: error,
      );
    }
  }

  Future<void> clear() async {
    try {
      final scopes = _readingSessionScopes(_ref.read(sourceRegistryProvider));
      await _ref
          .read(readingHistoryRepositoryProvider)
          .clearSessions(scopes: scopes);
    } on Exception catch (error) {
      AppLogger.instance.warning(
        'ReadingSessionRecorder',
        'clear failed',
        error: error,
      );
    }
  }

  Future<void> record(
    ReadingSessionDraft draft, {
    required String scope,
  }) async {
    try {
      await _ref
          .read(readingHistoryRepositoryProvider)
          .recordSession(draft, scope: scope);
    } on Exception catch (error) {
      AppLogger.instance.warning(
        'ReadingSessionRecorder',
        'record(${draft.bookId}) failed',
        error: error,
      );
    }
  }
}
