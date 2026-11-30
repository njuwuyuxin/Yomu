import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:yomu/l10n/app_localizations.dart';
import 'package:yomu/src/providers/local_catalog_mutator_provider.dart';
import 'package:yomu/src/widgets/local_series_picker_sheet.dart';
import 'package:yomu_domain/yomu_domain.dart';

/// 选择目标系列并将 [sourceSeries] 的全部书籍合并过去（保留目标系列标题与元数据）。
Future<bool> pickAndMergeLocalSeries(
  BuildContext context,
  WidgetRef ref,
  Series sourceSeries,
) async {
  final l10n = AppLocalizations.of(context);
  final messenger = ScaffoldMessenger.maybeOf(context);
  final pick = await showLocalSeriesPickerSheet(
    context,
    title: l10n.mergeIntoAnotherSeries,
    subtitle: l10n.mergeSeriesPickerSubtitle(sourceSeries.title),
    excludeSeriesIds: <String>{sourceSeries.id},
  );
  if (pick is! ExistingLocalSeriesPick) return false;
  await ref
      .read(localCatalogMutatorProvider)
      .mergeSeries(
        sourceSeriesIds: <String>[sourceSeries.id, pick.series.id],
        targetSeriesId: pick.series.id,
      );
  messenger
    ?..hideCurrentSnackBar()
    ..showSnackBar(
      SnackBar(content: Text(l10n.mergeSeriesIntoSuccess(pick.series.title))),
    );
  return true;
}

/// 选择目标系列（或新建系列）并将指定本地书籍移入其中。
Future<({bool moved, Set<String> emptiedSeriesIds})> pickAndMoveLocalBooks(
  BuildContext context,
  WidgetRef ref, {
  required List<String> bookIds,
  required String currentSeriesId,
}) async {
  if (bookIds.isEmpty) {
    return (moved: false, emptiedSeriesIds: const <String>{});
  }
  final l10n = AppLocalizations.of(context);
  final messenger = ScaffoldMessenger.maybeOf(context);
  final pick = await showLocalSeriesPickerSheet(
    context,
    title: l10n.moveBookToSeries,
    subtitle: l10n.moveToSeriesSubtitle(bookIds.length),
    excludeSeriesIds: <String>{currentSeriesId},
    allowCreateNew: true,
  );
  if (pick == null) {
    return (moved: false, emptiedSeriesIds: const <String>{});
  }

  final mutator = ref.read(localCatalogMutatorProvider);
  final String targetTitle;
  final Set<String> emptied;
  switch (pick) {
    case ExistingLocalSeriesPick(:final series):
      targetTitle = series.title;
      emptied = await mutator.moveBooksToSeries(
        bookIds: bookIds,
        targetSeriesId: series.id,
      );
    case NewLocalSeriesPick(:final title):
      final created = await mutator.moveBooksToNewSeries(
        bookIds: bookIds,
        title: title,
      );
      if (created == null) {
        return (moved: false, emptiedSeriesIds: const <String>{});
      }
      targetTitle = title;
      emptied = created.emptiedSeriesIds;
  }
  messenger
    ?..hideCurrentSnackBar()
    ..showSnackBar(
      SnackBar(
        content: Text(l10n.movedBooksToSeries(bookIds.length, targetTitle)),
      ),
    );
  return (moved: true, emptiedSeriesIds: emptied);
}
