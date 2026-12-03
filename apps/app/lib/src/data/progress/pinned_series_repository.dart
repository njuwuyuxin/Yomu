import 'package:yomu/src/data/progress/progress_database.dart';

/// 置顶系列持久化仓储（隔离 `ProgressDatabase` 与 `ProgressUserDao`）。
final class PinnedSeriesRepository {
  const PinnedSeriesRepository(this._progressDb);

  final ProgressDatabase _progressDb;

  Stream<void> watchUpdates() => _progressDb.pinnedSeriesUpdates().map((_) {});

  Future<List<String>> listIds(String serverId) =>
      _progressDb.pinnedSeries(serverId);

  Future<void> setPinned({
    required String serverId,
    required String seriesId,
    required bool pinned,
  }) => _progressDb.setPinned(
    serverId: serverId,
    seriesId: seriesId,
    pinned: pinned,
  );

  Future<void> replaceAll(String serverId, List<String> seriesIds) =>
      _progressDb.replacePinnedSeries(serverId, seriesIds);
}
