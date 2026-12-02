import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:yomu/src/data/action_result.dart';
import 'package:yomu/src/data/curation_ops.dart';
import 'package:yomu/src/providers/collections_controller.dart';
import 'package:yomu_domain/yomu_domain.dart';

/// 收藏集/阅读列表详情页移出单个成员的结果。
sealed class CurationRemovalOutcome {
  const CurationRemovalOutcome();
}

/// 移出后仍有剩余成员，已原地更新并保留移出前的快照供撤销恢复。
final class CurationMemberRemoved extends CurationRemovalOutcome {
  const CurationMemberRemoved({required this.previousIds});

  final List<String> previousIds;
}

/// 移出的是最后一项，整个收藏集/阅读列表已被删除。
final class CurationContainerDeleted extends CurationRemovalOutcome {
  const CurationContainerDeleted();
}

/// 收藏集与阅读列表详情页的命令控制器：
/// 收口所有写操作的异常翻译与成员计算逻辑，页面层零 `try/catch`。
final Provider<CurationDetailActions> curationDetailActionsProvider =
    Provider<CurationDetailActions>(CurationDetailActions.new);

final class CurationDetailActions {
  const CurationDetailActions(this._ref);

  final Ref _ref;

  // ── 收藏集 ────────────────────────────────────────────────────

  List<String> currentCollectionSeriesIds(
    Collection? detail,
    PageResult<Series>? page,
  ) {
    if (detail != null && detail.seriesIds.isNotEmpty) return detail.seriesIds;
    return <String>[for (final s in page?.items ?? const <Series>[]) s.id];
  }

  bool wouldRemovingSeriesEmptyCollection(
    List<String> currentIds,
    String seriesId,
  ) => removeMatchingIds(currentIds, <String>[seriesId]).isEmpty;

  Future<ActionResult<int>> addSeriesToCollection(
    String collectionId,
    List<String> seriesIds,
  ) => guardAction<int>(
    () => _ref
        .read(collectionsControllerProvider.notifier)
        .addSeries(collectionId, seriesIds),
    tag: 'CurationDetailActions.addSeriesToCollection',
  );

  Future<ActionResult<void>> renameCollection(
    String collectionId,
    String name,
  ) => guardAction<void>(
    () => _ref
        .read(collectionsControllerProvider.notifier)
        .rename(collectionId, name),
    tag: 'CurationDetailActions.renameCollection',
  );

  Future<ActionResult<void>> deleteCollection(String collectionId) =>
      guardAction<void>(
        () => _ref
            .read(collectionsControllerProvider.notifier)
            .delete(collectionId),
        tag: 'CurationDetailActions.deleteCollection',
      );

  /// 从收藏集移出指定系列；若已是最后一项则删除整个收藏集。
  Future<ActionResult<CurationRemovalOutcome>> removeSeriesFromCollection({
    required String collectionId,
    required List<String> currentIds,
    required String seriesId,
  }) => guardAction<CurationRemovalOutcome>(() async {
    final remaining = removeMatchingIds(currentIds, <String>[seriesId]);
    final controller = _ref.read(collectionsControllerProvider.notifier);
    if (remaining.isEmpty) {
      await controller.delete(collectionId);
      return const CurationContainerDeleted();
    }
    await controller.updateSeries(collectionId, remaining);
    return CurationMemberRemoved(previousIds: currentIds);
  }, tag: 'CurationDetailActions.removeSeriesFromCollection');

  Future<ActionResult<void>> restoreCollectionSeries(
    String collectionId,
    List<String> previousIds,
  ) => guardAction<void>(
    () => _ref
        .read(collectionsControllerProvider.notifier)
        .updateSeries(collectionId, previousIds),
    tag: 'CurationDetailActions.restoreCollectionSeries',
  );

  // ── 阅读列表 ──────────────────────────────────────────────────

  List<String> currentReadListBookIds(
    ReadList? detail,
    PageResult<Book>? page,
  ) {
    if (detail != null && detail.bookIds.isNotEmpty) return detail.bookIds;
    return <String>[for (final b in page?.items ?? const <Book>[]) b.id];
  }

  bool wouldRemovingBookEmptyReadList(List<String> currentIds, String bookId) =>
      removeMatchingIds(currentIds, <String>[bookId]).isEmpty;

  Future<ActionResult<void>> updateReadListInfo(
    String readListId, {
    required String name,
    required String summary,
  }) => guardAction<void>(
    () => _ref
        .read(collectionsControllerProvider.notifier)
        .updateReadList(readListId, name: name, summary: summary),
    tag: 'CurationDetailActions.updateReadListInfo',
  );

  Future<ActionResult<void>> deleteReadList(String readListId) =>
      guardAction<void>(
        () => _ref
            .read(collectionsControllerProvider.notifier)
            .deleteReadList(readListId),
        tag: 'CurationDetailActions.deleteReadList',
      );

  /// 从阅读列表移出指定书籍；若已是最后一项则删除整个阅读列表。
  Future<ActionResult<CurationRemovalOutcome>> removeBookFromReadList({
    required String readListId,
    required List<String> currentIds,
    required String bookId,
  }) => guardAction<CurationRemovalOutcome>(() async {
    final remaining = removeMatchingIds(currentIds, <String>[bookId]);
    final controller = _ref.read(collectionsControllerProvider.notifier);
    if (remaining.isEmpty) {
      await controller.deleteReadList(readListId);
      return const CurationContainerDeleted();
    }
    await controller.updateReadList(readListId, bookIds: remaining);
    return CurationMemberRemoved(previousIds: currentIds);
  }, tag: 'CurationDetailActions.removeBookFromReadList');

  Future<ActionResult<void>> restoreReadListBooks(
    String readListId,
    List<String> previousIds,
  ) => guardAction<void>(
    () => _ref
        .read(collectionsControllerProvider.notifier)
        .updateReadList(readListId, bookIds: previousIds),
    tag: 'CurationDetailActions.restoreReadListBooks',
  );
}
