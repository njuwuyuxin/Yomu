import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:yomu/l10n/app_localizations.dart';
import 'package:yomu/src/data/action_result.dart';
import 'package:yomu/src/data/shelf_view_options.dart';
import 'package:yomu/src/providers/local_cover_actions_provider.dart';
import 'package:yomu/src/widgets/action_feedback.dart';
import 'package:yomu/src/widgets/local_series_cover_tiles.dart';
import 'package:yomu/src/widgets/picker_sheet_shell.dart';
import 'package:yomu/src/widgets/shelf_views.dart';
import 'package:yomu_design_system/yomu_design_system.dart';
import 'package:yomu_domain/yomu_domain.dart';

/// 打开本地系列手动设置封面抽屉（可选单行本封面或上传自定义本地图片）。
Future<bool> showSetLocalSeriesCoverSheet(
  BuildContext context,
  WidgetRef ref,
  Series series,
) async {
  final l10n = AppLocalizations.of(context);
  final messenger = ScaffoldMessenger.maybeOf(context);
  final updated = await showModalBottomSheet<bool>(
    context: context,
    useRootNavigator: true,
    isScrollControlled: true,
    showDragHandle: true,
    useSafeArea: true,
    builder: (BuildContext context) => LocalSeriesCoverSheet(series: series),
  );
  if (updated == true) {
    messenger
      ?..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(l10n.coverUpdated)));
    return true;
  }
  return false;
}

/// 本地系列封面设置底部抽屉（暴露类供黄金图测试直接渲染）。
class LocalSeriesCoverSheet extends ConsumerStatefulWidget {
  const LocalSeriesCoverSheet({required this.series, super.key});

  final Series series;

  @override
  ConsumerState<LocalSeriesCoverSheet> createState() =>
      _LocalSeriesCoverSheetState();
}

class _LocalSeriesCoverSheetState extends ConsumerState<LocalSeriesCoverSheet> {
  bool _busy = false;
  bool _uploading = false;

  Future<void> _selectBook(Book book) async {
    if (_busy) return;
    unawaited(AppHaptics.selection());
    setState(() => _busy = true);
    final result = await ref
        .read(localCoverActionsProvider)
        .setSeriesCoverFromBook(seriesId: widget.series.id, bookId: book.id);
    if (!mounted) return;
    switch (result) {
      case ActionSuccess<bool>(value: true):
        Navigator.of(context).pop(true);
      case ActionSuccess<bool>(value: false) || ActionCancelled<bool>():
        setState(() => _busy = false);
        showActionSnackBar(
          ScaffoldMessenger.maybeOf(context),
          AppLocalizations.of(context).setCoverFailed,
        );
      case ActionFailure<bool>(:final failure):
        setState(() => _busy = false);
        showFailureSnackBar(
          ScaffoldMessenger.maybeOf(context),
          AppLocalizations.of(context),
          failure,
        );
    }
  }

  Future<void> _uploadCustomImage() async {
    if (_busy) return;
    unawaited(AppHaptics.selection());
    setState(() {
      _busy = true;
      _uploading = true;
    });
    final result = await ref
        .read(localCoverActionsProvider)
        .pickAndSetSeriesCustomCover(seriesId: widget.series.id);
    if (!mounted) return;
    switch (result) {
      case ActionSuccess<void>():
        Navigator.of(context).pop(true);
      case ActionCancelled<void>():
        setState(() {
          _busy = false;
          _uploading = false;
        });
      case ActionFailure<void>():
        setState(() {
          _busy = false;
          _uploading = false;
        });
        showActionSnackBar(
          ScaffoldMessenger.maybeOf(context),
          AppLocalizations.of(context).setCoverFailed,
        );
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final theme = Theme.of(context);
    final asyncData = ref.watch(
      localSeriesCoverSheetDataProvider(widget.series.id),
    );

    final Widget body;
    if (asyncData.hasError) {
      body = Padding(
        padding: const EdgeInsets.all(AppSpacing.lg),
        child: StatusView(
          icon: Icons.error_outline,
          title: l10n.retry,
          actionLabel: l10n.retry,
          onAction: () => ref.invalidate(
            localSeriesCoverSheetDataProvider(widget.series.id),
          ),
        ),
      );
    } else if (!asyncData.hasValue) {
      body = const Padding(
        padding: EdgeInsets.all(AppSpacing.xl),
        child: Center(child: CircularProgressIndicator()),
      );
    } else {
      final data = asyncData.value!;
      final activeBookId = data.activeVolumeBookId;
      body = Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          Padding(
            padding: const EdgeInsets.fromLTRB(
              AppSpacing.md,
              0,
              AppSpacing.md,
              AppSpacing.sm,
            ),
            child: Text(
              l10n.setSeriesCoverSubtitle(widget.series.title),
              style: theme.textTheme.bodySmall?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ),
          ),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: AppSpacing.md),
            child: SeriesUploadCoverCard(
              seriesId: widget.series.id,
              hasCustomCover: data.hasCustomCover,
              uploading: _uploading,
              disabled: _busy,
              onTap: () => unawaited(_uploadCustomImage()),
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(
              AppSpacing.md,
              AppSpacing.md,
              AppSpacing.md,
              AppSpacing.sm,
            ),
            child: Row(
              children: <Widget>[
                Expanded(
                  child: Text(
                    l10n.chooseVolumeCoverTitle,
                    style: theme.textTheme.labelLarge?.copyWith(
                      color: theme.colorScheme.onSurfaceVariant,
                    ),
                  ),
                ),
                Text(
                  l10n.bookCount(data.books.length),
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: theme.colorScheme.onSurfaceVariant,
                  ),
                ),
              ],
            ),
          ),
          if (data.books.isEmpty)
            Padding(
              padding: const EdgeInsets.all(AppSpacing.lg),
              child: StatusView(
                key: const Key('series-cover-books-empty'),
                icon: Icons.menu_book_outlined,
                title: l10n.noVolumesForCover,
              ),
            )
          else
            Flexible(
              child: GridView.builder(
                shrinkWrap: true,
                padding: const EdgeInsets.fromLTRB(
                  AppSpacing.md,
                  0,
                  AppSpacing.md,
                  AppSpacing.md,
                ),
                gridDelegate: shelfGridDelegate(ShelfCoverSize.small),
                itemCount: data.books.length,
                itemBuilder: (BuildContext context, int index) {
                  final book = data.books[index];
                  return SeriesVolumeCoverTile(
                    book: book,
                    selected: activeBookId == book.id,
                    disabled: _busy,
                    onTap: () => unawaited(_selectBook(book)),
                  );
                },
              ),
            ),
        ],
      );
    }

    return PickerSheetShell(
      sheetKey: const Key('local-series-cover-sheet'),
      maxHeightFactor: 0.82,
      title: l10n.setSeriesCover,
      body: body,
      footer: OutlinedButton(
        onPressed: _busy ? null : () => Navigator.of(context).pop(false),
        child: Text(l10n.cancel),
      ),
    );
  }
}
