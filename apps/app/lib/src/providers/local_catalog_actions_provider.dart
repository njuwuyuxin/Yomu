import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:yomu/src/data/action_result.dart';
import 'package:yomu/src/providers/library_providers.dart';
import 'package:yomu/src/providers/source_registry_provider.dart';
import 'package:yomu_domain/yomu_domain.dart';
import 'package:yomu_local_archive/yomu_local_archive.dart';

/// 本地编目写命令控制器（不直接接触数据库与 UI 控件，统一经 [ActionResult] 收口错误并刷新书架状态）。
final Provider<LocalCatalogActions> localCatalogActionsProvider =
    Provider<LocalCatalogActions>(LocalCatalogActions.new);

final class LocalCatalogActions {
  const LocalCatalogActions(this._ref);

  final Ref _ref;

  /// 修改本地系列元数据并立即刷新详情与书架。
  Future<ActionResult<void>> editSeries(
    String seriesId, {
    required String title,
    String? summary,
    List<String>? authors,
    List<String>? tags,
    ReadingDirection? readingDirection,
  }) => guardAction<void>(() async {
    await _ref
        .read(localCatalogRepositoryProvider)
        .editSeries(
          seriesId,
          title: title,
          summary: summary,
          authors: authors,
          tags: tags,
          readingDirection: readingDirection,
        );
    _invalidateCatalog();
  }, tag: 'LocalCatalogActions.editSeries');

  /// 修改本地单本书籍标题与卷号。
  Future<ActionResult<void>> editBook(
    String bookId, {
    required String seriesId,
    required String name,
    required String number,
  }) => guardAction<void>(() async {
    await _ref
        .read(localCatalogRepositoryProvider)
        .editBook(bookId, name: name, number: number);
    _invalidateCatalog();
  }, tag: 'LocalCatalogActions.editBook');

  /// 将多个本地系列合并为一个系列。
  Future<ActionResult<void>> mergeSeries({
    required List<String> sourceSeriesIds,
    required String targetSeriesId,
    String? mergedTitle,
  }) => guardAction<void>(() async {
    await _ref
        .read(localCatalogRepositoryProvider)
        .mergeSeries(
          sourceSeriesIds: sourceSeriesIds,
          targetSeriesId: targetSeriesId,
          mergedTitle: mergedTitle,
        );
    _invalidateCatalog();
  }, tag: 'LocalCatalogActions.mergeSeries');

  /// 将多卷系列中的单册拆分为独立系列。
  Future<ActionResult<String?>> splitBookToOwnSeries(
    String bookId, {
    required String currentSeriesId,
  }) => guardAction<String?>(() async {
    final newSeriesId = await _ref
        .read(localCatalogRepositoryProvider)
        .splitBookToOwnSeries(bookId);
    if (newSeriesId != null && newSeriesId != currentSeriesId) {
      _invalidateCatalog();
    }
    return newSeriesId;
  }, tag: 'LocalCatalogActions.splitBookToOwnSeries');

  /// 将一本或多本本地书籍移入已有目标系列，返回因移空而被清理的原系列 ID 集合。
  Future<ActionResult<Set<String>>> moveBooksToSeries({
    required List<String> bookIds,
    required String targetSeriesId,
  }) => guardAction<Set<String>>(() async {
    final emptied = await _ref
        .read(localCatalogRepositoryProvider)
        .moveBooksToSeries(bookIds: bookIds, targetSeriesId: targetSeriesId);
    _invalidateCatalog();
    return emptied;
  }, tag: 'LocalCatalogActions.moveBooksToSeries');

  /// 新建本地系列并将指定书籍迁入其中。
  Future<ActionResult<({String newSeriesId, Set<String> emptiedSeriesIds})?>>
  moveBooksToNewSeries({
    required List<String> bookIds,
    required String title,
  }) => guardAction<({String newSeriesId, Set<String> emptiedSeriesIds})?>(
    () async {
      final result = await _ref
          .read(localCatalogRepositoryProvider)
          .moveBooksToNewSeries(bookIds: bookIds, title: title);
      if (result != null) {
        _invalidateCatalog();
      }
      return result;
    },
    tag: 'LocalCatalogActions.moveBooksToNewSeries',
  );

  /// 分析本地书库，产出零散系列「智能整理」建议（只读不改库）。
  Future<ActionResult<List<SeriesMergeSuggestion>>>
  analyzeAutoOrganizeSuggestions() => guardAction<List<SeriesMergeSuggestion>>(
    () => _ref
        .read(localCatalogRepositoryProvider)
        .analyzeAutoOrganizeSuggestions(),
    tag: 'LocalCatalogActions.analyzeAutoOrganizeSuggestions',
  );

  /// 应用用户确认后的「智能整理」建议列表，返回成功合并的组数。
  Future<ActionResult<int>> applyAutoOrganizeSuggestions(
    List<SeriesMergeSuggestion> suggestions,
  ) => guardAction<int>(() async {
    final applied = await _ref
        .read(localCatalogRepositoryProvider)
        .applyAutoOrganizeSuggestions(suggestions);
    if (applied > 0) {
      _invalidateCatalog();
    }
    return applied;
  }, tag: 'LocalCatalogActions.applyAutoOrganizeSuggestions');

  /// 删除单本本地书籍并回收沙盒空间；返回值表示所属系列是否变空而被一并移除。
  Future<ActionResult<bool>> deleteBook(String bookId, {String? seriesId}) =>
      guardAction<bool>(() async {
        final seriesDeleted = await _ref
            .read(localCatalogRepositoryProvider)
            .deleteBook(bookId);
        _invalidateCatalog();
        return seriesDeleted;
      }, tag: 'LocalCatalogActions.deleteBook');

  /// 批量删除一个或多个本地系列及其全部沙盒文件，返回实际移除的系列数。
  Future<ActionResult<int>> deleteSeries(Iterable<String> seriesIds) =>
      guardAction<int>(() async {
        final removed = await _ref
            .read(localCatalogRepositoryProvider)
            .deleteSeries(seriesIds);
        if (removed > 0) {
          _invalidateCatalog();
        }
        return removed;
      }, tag: 'LocalCatalogActions.deleteSeries');

  void _invalidateCatalog() {
    invalidateLocalCatalogProviders(_ref, includeCuration: true);
  }
}
