import 'dart:convert';

import 'package:drift/drift.dart';
import 'package:yomu/src/data/local/local_catalog_database.dart';
import 'package:yomu/src/data/local/local_catalog_edit_dao.dart';
import 'package:yomu/src/data/local/local_catalog_write_dao.dart';
import 'package:yomu_domain/yomu_domain.dart';
import 'package:yomu_local_archive/yomu_local_archive.dart';

/// [LocalCatalogDatabase] 的本地书籍跨系列迁移与零散系列「智能整理」事务扩展。
extension LocalCatalogOrganizeDao on LocalCatalogDatabase {
  /// 将一本或多本本地书籍移入已有目标系列 [targetSeriesId]。
  ///
  /// 自动修复原系列封面引用、清理被移空的源系列，并同步修正收藏集与置顶记录；
  /// 返回因移空而被自动删除的源系列 ID 集合。
  Future<Set<String>> moveLocalBooksToSeries({
    required List<String> bookIds,
    required String targetSeriesId,
  }) {
    return transaction(
      () => _moveLocalBooksTx(bookIds: bookIds, targetSeriesId: targetSeriesId),
    );
  }

  /// 新建本地系列并将指定书籍移入其中，自动清理被移空的原系列。
  Future<({String newSeriesId, Set<String> emptiedSeriesIds})?>
  moveLocalBooksToNewSeries({
    required List<String> bookIds,
    required String title,
    required String Function() generateSeriesId,
  }) {
    return transaction(() async {
      final cleanTitle = title.trim();
      final uniqueIds = bookIds.toSet().toList(growable: false);
      if (cleanTitle.isEmpty || uniqueIds.isEmpty) return null;

      final existingBooks = await (select(
        localBooksRows,
      )..where((t) => t.id.isIn(uniqueIds))).get();
      if (existingBooks.isEmpty) return null;

      final firstOldSeries =
          await (select(localSeriesRows)
                ..where((t) => t.id.equals(existingBooks.first.seriesId)))
              .getSingleOrNull();
      final now = DateTime.now().toUtc();
      final newSeriesId = generateSeriesId();

      await into(localSeriesRows).insert(
        LocalSeriesRowsCompanion.insert(
          id: newSeriesId,
          title: cleanTitle,
          titleSort: normalizeTitleSort(cleanTitle),
          readingDirection: Value<String>(
            firstOldSeries?.readingDirection ?? ReadingDirection.unknown.name,
          ),
          coverBookId: Value<String?>(existingBooks.first.id),
          metadataLocked: const Value<bool>(true),
          createdAt: now,
          updatedAt: now,
        ),
      );

      final emptied = await _moveLocalBooksTx(
        bookIds: uniqueIds,
        targetSeriesId: newSeriesId,
      );
      return (newSeriesId: newSeriesId, emptiedSeriesIds: emptied);
    });
  }

  /// 扫描当前本地书库，生成零散系列「智能整理」合并预览建议（纯只读）。
  Future<List<SeriesMergeSuggestion>>
  analyzeLocalAutoOrganizeSuggestions() async {
    final seriesRows = await select(localSeriesRows).get();
    if (seriesRows.length < 2) return const <SeriesMergeSuggestion>[];
    final bookRows = await select(localBooksRows).get();
    final booksBySeries = <String, List<LocalBooksRow>>{};
    for (final b in bookRows) {
      booksBySeries.putIfAbsent(b.seriesId, () => <LocalBooksRow>[]).add(b);
    }

    final candidates = <OrganizeSeriesCandidate>[
      for (final row in seriesRows)
        OrganizeSeriesCandidate(
          id: row.id,
          title: row.title,
          booksCount: booksBySeries[row.id]?.length ?? 0,
          bookNames: <String>[
            for (final b in booksBySeries[row.id] ?? const <LocalBooksRow>[])
              b.name,
          ],
          authors: decodeJsonStringList(row.authorsJson),
          metadataLocked: row.metadataLocked,
          createdAt: row.createdAt,
        ),
    ];
    return planAutoOrganizeSeries(candidates);
  }

  /// 执行用户确认后的多组「智能整理」合并计划，并自动补全缺失卷号以便按卷升序排列。
  /// 可通过 [onSeriesRemoved] 回调通知上层同步清理用户资产库中的置顶记录。
  Future<int> applyAutoOrganizeSuggestions(
    List<SeriesMergeSuggestion> suggestions, {
    Future<void> Function(Set<String> removedSeriesIds)? onSeriesRemoved,
  }) async {
    if (suggestions.isEmpty) return 0;
    var applied = 0;
    final removedAll = <String>{};
    for (final plan in suggestions) {
      if (plan.sourceSeriesIds.length < 2) continue;
      final targetExists = await (select(
        localSeriesRows,
      )..where((t) => t.id.equals(plan.targetSeriesId))).getSingleOrNull();
      if (targetExists == null) continue;

      final removed = await mergeLocalSeriesInto(
        sourceSeriesIds: plan.sourceSeriesIds,
        targetSeriesId: plan.targetSeriesId,
        mergedTitle: plan.suggestedTitle,
      );
      removedAll.addAll(removed);
      await _backfillMissingBookNumbers(plan.targetSeriesId);
      applied++;
    }
    if (removedAll.isNotEmpty && onSeriesRemoved != null) {
      await onSeriesRemoved(removedAll);
    }
    return applied;
  }

  Future<Set<String>> _moveLocalBooksTx({
    required List<String> bookIds,
    required String targetSeriesId,
  }) async {
    final target = await (select(
      localSeriesRows,
    )..where((t) => t.id.equals(targetSeriesId))).getSingleOrNull();
    if (target == null) return const <String>{};

    final uniqueIds = bookIds.toSet().toList(growable: false);
    if (uniqueIds.isEmpty) return const <String>{};

    final rows = await (select(
      localBooksRows,
    )..where((t) => t.id.isIn(uniqueIds))).get();
    final toMove = rows
        .where((b) => b.seriesId != targetSeriesId)
        .toList(growable: false);
    if (toMove.isEmpty) return const <String>{};

    final now = DateTime.now().toUtc();
    final movedIds = <String>{for (final b in toMove) b.id};
    final affectedSources = <String>{for (final b in toMove) b.seriesId};

    await (update(
      localBooksRows,
    )..where((t) => t.id.isIn(movedIds.toList(growable: false)))).write(
      LocalBooksRowsCompanion(seriesId: Value<String>(targetSeriesId)),
    );

    await (update(
      localSeriesRows,
    )..where((t) => t.id.equals(targetSeriesId))).write(
      LocalSeriesRowsCompanion(
        coverBookId: target.coverBookId == null
            ? Value<String?>(toMove.first.id)
            : const Value.absent(),
        metadataLocked: const Value<bool>(true),
        updatedAt: Value<DateTime>(now),
      ),
    );

    final emptiedIds = <String>{};
    for (final oldSid in affectedSources) {
      final remaining = await (select(
        localBooksRows,
      )..where((t) => t.seriesId.equals(oldSid))).get();
      if (remaining.isEmpty) {
        await (delete(localSeriesRows)..where((t) => t.id.equals(oldSid))).go();
        emptiedIds.add(oldSid);
      } else {
        final oldSeries = await (select(
          localSeriesRows,
        )..where((t) => t.id.equals(oldSid))).getSingleOrNull();
        if (oldSeries != null &&
            (oldSeries.coverBookId == null ||
                movedIds.contains(oldSeries.coverBookId))) {
          remaining.sort((a, b) {
            final cmp = a.numberSort.compareTo(b.numberSort);
            return cmp != 0 ? cmp : a.name.compareTo(b.name);
          });
          await (update(
            localSeriesRows,
          )..where((t) => t.id.equals(oldSid))).write(
            LocalSeriesRowsCompanion(
              coverBookId: Value<String?>(remaining.first.id),
              updatedAt: Value<DateTime>(now),
            ),
          );
        }
      }
    }

    if (emptiedIds.isNotEmpty) {
      final collections = await select(localCollectionsRows).get();
      for (final col in collections) {
        final ids = decodeJsonStringList(col.seriesIdsJson);
        var touched = false;
        final seen = <String>{};
        final nextIds = <String>[];
        for (final id in ids) {
          final mapped = emptiedIds.contains(id) ? targetSeriesId : id;
          if (mapped != id) touched = true;
          if (seen.add(mapped)) nextIds.add(mapped);
        }
        if (touched) {
          await (update(
            localCollectionsRows,
          )..where((t) => t.id.equals(col.id))).write(
            LocalCollectionsRowsCompanion(
              seriesIdsJson: Value<String>(jsonEncode(nextIds)),
              updatedAt: Value<DateTime>(now),
            ),
          );
        }
      }
    }

    return emptiedIds;
  }

  Future<void> _backfillMissingBookNumbers(String seriesId) async {
    final books = await (select(
      localBooksRows,
    )..where((t) => t.seriesId.equals(seriesId))).get();
    for (final book in books) {
      if (book.number.trim().isNotEmpty || book.numberSort != 0) continue;
      final parsed = parseComicTitleAndVolume(book.name);
      if (parsed.hasVolumeToken && parsed.number.isNotEmpty) {
        await (update(
          localBooksRows,
        )..where((t) => t.id.equals(book.id))).write(
          LocalBooksRowsCompanion(
            number: Value<String>(parsed.number),
            numberSort: Value<double>(parsed.numberSort),
          ),
        );
      }
    }
  }
}
