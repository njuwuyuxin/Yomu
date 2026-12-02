import 'dart:async';
import 'dart:typed_data';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:yomu/l10n/app_localizations.dart';
import 'package:yomu/src/providers/library_providers.dart';
import 'package:yomu/src/widgets/cover_image.dart';
import 'package:yomu/src/widgets/picker_sheet_shell.dart';
import 'package:yomu_design_system/yomu_design_system.dart';
import 'package:yomu_domain/yomu_domain.dart';

export 'package:yomu/src/widgets/local_series_organize_actions.dart';

/// 本地目标系列选择器的返回结果。
sealed class LocalSeriesPickResult {
  const LocalSeriesPickResult();
}

final class ExistingLocalSeriesPick extends LocalSeriesPickResult {
  const ExistingLocalSeriesPick(this.series);

  final Series series;
}

final class NewLocalSeriesPick extends LocalSeriesPickResult {
  const NewLocalSeriesPick(this.title);

  final String title;
}

/// 弹出本地目标系列选择器，支持合并单系列或迁移书籍。
Future<LocalSeriesPickResult?> showLocalSeriesPickerSheet(
  BuildContext context, {
  required String title,
  String? subtitle,
  Set<String> excludeSeriesIds = const <String>{},
  bool allowCreateNew = false,
}) => showModalBottomSheet<LocalSeriesPickResult>(
  context: context,
  useRootNavigator: true,
  isScrollControlled: true,
  showDragHandle: true,
  useSafeArea: true,
  builder: (BuildContext context) => _LocalSeriesPickerSheet(
    title: title,
    subtitle: subtitle,
    excludeSeriesIds: excludeSeriesIds,
    allowCreateNew: allowCreateNew,
  ),
);

class _LocalSeriesPickerSheet extends ConsumerStatefulWidget {
  const _LocalSeriesPickerSheet({
    required this.title,
    required this.excludeSeriesIds,
    required this.allowCreateNew,
    this.subtitle,
  });

  final String title;
  final String? subtitle;
  final Set<String> excludeSeriesIds;
  final bool allowCreateNew;

  @override
  ConsumerState<_LocalSeriesPickerSheet> createState() =>
      _LocalSeriesPickerSheetState();
}

class _LocalSeriesPickerSheetState
    extends ConsumerState<_LocalSeriesPickerSheet> {
  String _query = '';

  Future<void> _promptCreateNew() async {
    final l10n = AppLocalizations.of(context);
    var draft = '';
    final createdTitle = await showDialog<String>(
      context: context,
      builder: (BuildContext ctx) => AlertDialog(
        key: const Key('local-series-create-dialog'),
        title: Text(l10n.createNewSeriesAndMove),
        content: TextFormField(
          key: const Key('local-series-create-field'),
          autofocus: true,
          textInputAction: TextInputAction.done,
          onChanged: (String v) => draft = v,
          onFieldSubmitted: (_) => Navigator.of(ctx).pop(draft.trim()),
          decoration: InputDecoration(labelText: l10n.createNewSeriesTitleHint),
        ),
        actions: <Widget>[
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(),
            child: Text(l10n.cancel),
          ),
          FilledButton(
            key: const Key('local-series-create-ok'),
            onPressed: () => Navigator.of(ctx).pop(draft.trim()),
            child: Text(MaterialLocalizations.of(ctx).okButtonLabel),
          ),
        ],
      ),
    );
    if (createdTitle != null && createdTitle.isNotEmpty && mounted) {
      Navigator.of(context).pop(NewLocalSeriesPick(createdTitle));
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final theme = Theme.of(context);
    final asyncSeries = ref.watch(allLocalSeriesProvider);

    final Widget body;
    if (asyncSeries.hasError) {
      body = Padding(
        padding: const EdgeInsets.all(AppSpacing.lg),
        child: StatusView(
          icon: Icons.error_outline,
          title: l10n.retry,
          actionLabel: l10n.retry,
          onAction: () => ref.invalidate(allLocalSeriesProvider),
        ),
      );
    } else if (!asyncSeries.hasValue) {
      body = const Padding(
        padding: EdgeInsets.all(AppSpacing.xl),
        child: Center(child: CircularProgressIndicator()),
      );
    } else {
      final all = asyncSeries.value!;
      final q = _query.trim().toLowerCase();
      final filtered = <Series>[
        for (final s in all)
          if (!widget.excludeSeriesIds.contains(s.id) &&
              (q.isEmpty ||
                  s.title.toLowerCase().contains(q) ||
                  s.authors.any((a) => a.toLowerCase().contains(q))))
            s,
      ];

      body = Column(
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          if (widget.subtitle != null)
            Padding(
              padding: const EdgeInsets.fromLTRB(
                AppSpacing.md,
                0,
                AppSpacing.md,
                AppSpacing.xs,
              ),
              child: Align(
                alignment: Alignment.centerLeft,
                child: Text(
                  widget.subtitle!,
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: theme.colorScheme.onSurfaceVariant,
                  ),
                ),
              ),
            ),
          if (filtered.isEmpty)
            Padding(
              padding: const EdgeInsets.all(AppSpacing.lg),
              child: StatusView(
                key: const Key('local-series-picker-empty'),
                icon: Icons.library_books_outlined,
                title: l10n.noOtherLocalSeries,
              ),
            )
          else
            Flexible(
              child: ListView.separated(
                shrinkWrap: true,
                itemCount: filtered.length,
                separatorBuilder: (BuildContext _, int _) =>
                    const Divider(height: AppSizes.hairline),
                itemBuilder: (BuildContext context, int index) {
                  final series = filtered[index];
                  return _SeriesPickerTile(
                    series: series,
                    onTap: () {
                      unawaited(AppHaptics.selection());
                      Navigator.of(context)
                          .pop(ExistingLocalSeriesPick(series));
                    },
                  );
                },
              ),
            ),
        ],
      );
    }

    return PickerSheetShell(
      sheetKey: const Key('local-series-picker-sheet'),
      maxHeightFactor: 0.78,
      title: widget.title,
      headerAction: widget.allowCreateNew
          ? TextButton.icon(
              key: const Key('local-series-picker-create'),
              onPressed: () => unawaited(_promptCreateNew()),
              icon: const Icon(Icons.add, size: AppSizes.iconSm),
              label: Text(l10n.createNewSeriesAndMove),
            )
          : null,
      showSearch: true,
      searchKey: const Key('local-series-picker-search'),
      searchHint: l10n.searchSeriesHint,
      onSearchChanged: (String v) => setState(() => _query = v),
      body: body,
      footer: OutlinedButton(
        onPressed: () => Navigator.of(context).pop(),
        child: Text(l10n.cancel),
      ),
    );
  }
}

class _SeriesPickerTile extends ConsumerWidget {
  const _SeriesPickerTile({required this.series, required this.onTap});

  final Series series;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = AppLocalizations.of(context);
    final theme = Theme.of(context);
    final cover = ref.watch(
      seriesCoverProvider((sourceKey: series.sourceKey, id: series.id)),
    );
    final bytes = switch (cover) {
      AsyncData<Uint8List?>(:final value) => value,
      _ => null,
    };

    return ListTile(
      key: Key('local-series-pick-${series.id}'),
      leading: ClipRRect(
        borderRadius: BorderRadius.circular(AppRadii.sm),
        child: SizedBox(
          width: AppSpacing.xl,
          height: AppSpacing.xxl,
          child: bytes == null
              ? DecoratedBox(
                  decoration: BoxDecoration(
                    color: theme.colorScheme.surfaceContainerHighest,
                  ),
                  child: Icon(
                    Icons.menu_book_outlined,
                    size: AppSizes.iconSm,
                    color: theme.colorScheme.onSurfaceVariant,
                  ),
                )
              : CoverImage(bytes: bytes),
        ),
      ),
      title: Text(series.title, maxLines: 1, overflow: TextOverflow.ellipsis),
      subtitle: Text(
        l10n.bookCount(series.booksCount),
        style: theme.textTheme.bodySmall?.copyWith(
          color: theme.colorScheme.onSurfaceVariant,
        ),
      ),
      trailing: const Icon(Icons.chevron_right),
      onTap: onTap,
    );
  }
}
