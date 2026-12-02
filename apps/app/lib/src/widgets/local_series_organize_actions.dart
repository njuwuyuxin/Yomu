import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:yomu/l10n/app_localizations.dart';
import 'package:yomu/src/data/action_result.dart';
import 'package:yomu/src/providers/local_catalog_actions_provider.dart';
import 'package:yomu/src/widgets/action_feedback.dart';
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
  final result = await ref
      .read(localCatalogActionsProvider)
      .mergeSeries(
        sourceSeriesIds: <String>[sourceSeries.id, pick.series.id],
        targetSeriesId: pick.series.id,
      );
  switch (result) {
    case ActionSuccess<void>():
      showActionSnackBar(
        messenger,
        l10n.mergeSeriesIntoSuccess(pick.series.title),
      );
      return true;
    case ActionCancelled<void>():
      return false;
    case ActionFailure<void>(:final failure):
      showFailureSnackBar(messenger, l10n, failure);
      return false;
  }
}

/// 选择目标系列（或新建系列）并将指定本地书籍移入其中。
Future<({bool moved, Set<String> emptiedSeriesIds})> pickAndMoveLocalBooks(
  BuildContext context,
  WidgetRef ref, {
  required List<String> bookIds,
  required String currentSeriesId,
}) async {
  const notMoved = (moved: false, emptiedSeriesIds: <String>{});
  if (bookIds.isEmpty) return notMoved;

  final l10n = AppLocalizations.of(context);
  final messenger = ScaffoldMessenger.maybeOf(context);
  final pick = await showLocalSeriesPickerSheet(
    context,
    title: l10n.moveBookToSeries,
    subtitle: l10n.moveToSeriesSubtitle(bookIds.length),
    excludeSeriesIds: <String>{currentSeriesId},
    allowCreateNew: true,
  );
  if (pick == null) return notMoved;

  final actions = ref.read(localCatalogActionsProvider);
  final String targetTitle;
  final Set<String> emptied;
  switch (pick) {
    case ExistingLocalSeriesPick(:final series):
      targetTitle = series.title;
      final result = await actions.moveBooksToSeries(
        bookIds: bookIds,
        targetSeriesId: series.id,
      );
      switch (result) {
        case ActionSuccess<Set<String>>(:final value):
          emptied = value;
        case ActionCancelled<Set<String>>():
          return notMoved;
        case ActionFailure<Set<String>>(:final failure):
          showFailureSnackBar(messenger, l10n, failure);
          return notMoved;
      }
    case NewLocalSeriesPick(:final title):
      final result = await actions.moveBooksToNewSeries(
        bookIds: bookIds,
        title: title,
      );
      switch (result) {
        case ActionSuccess<
          ({String newSeriesId, Set<String> emptiedSeriesIds})?
        >(:final value):
          if (value == null) return notMoved;
          targetTitle = title;
          emptied = value.emptiedSeriesIds;
        case ActionCancelled<
          ({String newSeriesId, Set<String> emptiedSeriesIds})?
        >():
          return notMoved;
        case ActionFailure<
          ({String newSeriesId, Set<String> emptiedSeriesIds})?
        >(:final failure):
          showFailureSnackBar(messenger, l10n, failure);
          return notMoved;
      }
  }
  showActionSnackBar(
    messenger,
    l10n.movedBooksToSeries(bookIds.length, targetTitle),
  );
  return (moved: true, emptiedSeriesIds: emptied);
}
