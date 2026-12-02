import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:yomu/l10n/app_localizations.dart';
import 'package:yomu/src/data/action_result.dart';
import 'package:yomu/src/providers/local_catalog_actions_provider.dart';
import 'package:yomu/src/widgets/action_feedback.dart';
import 'package:yomu/src/widgets/picker_sheet_shell.dart';
import 'package:yomu_design_system/yomu_design_system.dart';
import 'package:yomu_local_archive/yomu_local_archive.dart';

/// 打开「智能整理本地系列」预览与勾选合并抽屉，返回实际合并的组数。
Future<int> showLocalAutoOrganizeSheet(
  BuildContext context,
  WidgetRef ref,
) async {
  final l10n = AppLocalizations.of(context);
  final messenger = ScaffoldMessenger.maybeOf(context);
  final applied = await showModalBottomSheet<int>(
    context: context,
    useRootNavigator: true,
    isScrollControlled: true,
    showDragHandle: true,
    useSafeArea: true,
    builder: (BuildContext context) => const LocalAutoOrganizeSheet(),
  );
  final count = applied ?? 0;
  if (count > 0) {
    messenger
      ?..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(l10n.autoOrganizeDone(count))));
  }
  return count;
}

class LocalAutoOrganizeSheet extends ConsumerStatefulWidget {
  const LocalAutoOrganizeSheet({super.key});

  @override
  ConsumerState<LocalAutoOrganizeSheet> createState() =>
      _LocalAutoOrganizeSheetState();
}

class _LocalAutoOrganizeSheetState
    extends ConsumerState<LocalAutoOrganizeSheet> {
  List<SeriesMergeSuggestion>? _suggestions;
  final Set<int> _selected = <int>{};
  final Map<int, String> _customTitles = <int, String>{};
  bool _applying = false;

  @override
  void initState() {
    super.initState();
    unawaited(_load());
  }

  Future<void> _load() async {
    final result = await ref
        .read(localCatalogActionsProvider)
        .analyzeAutoOrganizeSuggestions();
    if (!mounted) return;
    switch (result) {
      case ActionSuccess<List<SeriesMergeSuggestion>>(value: final list):
        setState(() {
          _suggestions = list;
          _selected
            ..clear()
            ..addAll(List<int>.generate(list.length, (int i) => i));
        });
      case ActionCancelled<List<SeriesMergeSuggestion>>():
        setState(() => _suggestions = const <SeriesMergeSuggestion>[]);
      case ActionFailure<List<SeriesMergeSuggestion>>(:final failure):
        setState(() => _suggestions = const <SeriesMergeSuggestion>[]);
        showFailureSnackBar(
          ScaffoldMessenger.maybeOf(context),
          AppLocalizations.of(context),
          failure,
        );
    }
  }

  Future<void> _editTitle(int index, String currentTitle) async {
    final l10n = AppLocalizations.of(context);
    var draft = currentTitle;
    final renamed = await showDialog<String>(
      context: context,
      builder: (BuildContext ctx) => AlertDialog(
        key: const Key('auto-organize-rename-dialog'),
        title: Text(l10n.autoOrganizeEditTitle),
        content: TextFormField(
          key: const Key('auto-organize-rename-field'),
          initialValue: currentTitle,
          autofocus: true,
          textInputAction: TextInputAction.done,
          onChanged: (String v) => draft = v,
          onFieldSubmitted: (_) => Navigator.of(ctx).pop(draft.trim()),
          decoration: InputDecoration(labelText: l10n.mergeTargetSeriesHint),
        ),
        actions: <Widget>[
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(),
            child: Text(l10n.cancel),
          ),
          FilledButton(
            key: const Key('auto-organize-rename-ok'),
            onPressed: () => Navigator.of(ctx).pop(draft.trim()),
            child: Text(MaterialLocalizations.of(ctx).okButtonLabel),
          ),
        ],
      ),
    );
    if (renamed != null && renamed.isNotEmpty && mounted) {
      setState(() => _customTitles[index] = renamed);
    }
  }

  Future<void> _applySelected() async {
    final list = _suggestions;
    if (list == null || _selected.isEmpty || _applying) return;
    setState(() => _applying = true);
    final chosen = <SeriesMergeSuggestion>[
      for (var i = 0; i < list.length; i++)
        if (_selected.contains(i))
          SeriesMergeSuggestion(
            targetSeriesId: list[i].targetSeriesId,
            sourceSeriesIds: list[i].sourceSeriesIds,
            suggestedTitle: _customTitles[i] ?? list[i].suggestedTitle,
            totalBooksCount: list[i].totalBooksCount,
            memberTitles: list[i].memberTitles,
            reason: list[i].reason,
          ),
    ];
    final result = await ref
        .read(localCatalogActionsProvider)
        .applyAutoOrganizeSuggestions(chosen);
    if (!mounted) return;
    switch (result) {
      case ActionSuccess<int>(value: final applied):
        Navigator.of(context).pop(applied);
      case ActionCancelled<int>():
        setState(() => _applying = false);
      case ActionFailure<int>(:final failure):
        setState(() => _applying = false);
        showFailureSnackBar(
          ScaffoldMessenger.maybeOf(context),
          AppLocalizations.of(context),
          failure,
        );
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final theme = Theme.of(context);
    final suggestions = _suggestions;
    final allSelected =
        suggestions != null &&
        suggestions.isNotEmpty &&
        _selected.length == suggestions.length;

    final Widget body;
    if (suggestions == null) {
      body = const Padding(
        padding: EdgeInsets.all(AppSpacing.xl),
        child: Center(child: CircularProgressIndicator()),
      );
    } else if (suggestions.isEmpty) {
      body = Padding(
        padding: const EdgeInsets.all(AppSpacing.lg),
        child: StatusView(
          key: const Key('auto-organize-empty'),
          icon: Icons.check_circle_outline,
          title: l10n.autoOrganizeEmptyTitle,
          message: l10n.autoOrganizeEmptyBody,
        ),
      );
    } else {
      body = Column(
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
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
                l10n.autoOrganizeSummary(suggestions.length),
                style: theme.textTheme.bodySmall?.copyWith(
                  color: theme.colorScheme.onSurfaceVariant,
                ),
              ),
            ),
          ),
          Flexible(
            child: ListView.separated(
              shrinkWrap: true,
              itemCount: suggestions.length,
              separatorBuilder: (BuildContext _, int _) =>
                  const Divider(height: AppSizes.hairline),
              itemBuilder: (BuildContext context, int index) {
                final item = suggestions[index];
                final title = _customTitles[index] ?? item.suggestedTitle;
                final checked = _selected.contains(index);
                return _OrganizeSuggestionTile(
                  index: index,
                  title: title,
                  suggestion: item,
                  checked: checked,
                  enabled: !_applying,
                  onToggle: () {
                    unawaited(AppHaptics.selection());
                    setState(() {
                      if (checked) {
                        _selected.remove(index);
                      } else {
                        _selected.add(index);
                      }
                    });
                  },
                  onRename: () => unawaited(_editTitle(index, title)),
                );
              },
            ),
          ),
        ],
      );
    }

    final Widget footer = (suggestions == null || suggestions.isEmpty)
        ? OutlinedButton(
            key: const Key('auto-organize-close'),
            onPressed: () => Navigator.of(context).pop(0),
            child: Text(MaterialLocalizations.of(context).okButtonLabel),
          )
        : GlassPillButton(
            key: const Key('auto-organize-apply'),
            expanded: true,
            busy: _applying,
            icon: Icons.auto_fix_high_outlined,
            label: l10n.autoOrganizeApplyAction(_selected.length),
            onPressed: _selected.isEmpty || _applying ? null : _applySelected,
          );

    return PickerSheetShell(
      sheetKey: const Key('local-auto-organize-sheet'),
      maxHeightFactor: 0.82,
      title: l10n.autoOrganizeSheetTitle,
      headerAction: (suggestions != null && suggestions.isNotEmpty)
          ? TextButton(
              key: const Key('auto-organize-toggle-all'),
              onPressed: _applying
                  ? null
                  : () {
                      setState(() {
                        if (allSelected) {
                          _selected.clear();
                        } else {
                          _selected.addAll(
                            List<int>.generate(
                              suggestions.length,
                              (int i) => i,
                            ),
                          );
                        }
                      });
                    },
              child: Text(allSelected ? l10n.deselectAll : l10n.selectAll),
            )
          : null,
      body: body,
      footer: footer,
    );
  }
}

class _OrganizeSuggestionTile extends StatelessWidget {
  const _OrganizeSuggestionTile({
    required this.index,
    required this.title,
    required this.suggestion,
    required this.checked,
    required this.enabled,
    required this.onToggle,
    required this.onRename,
  });

  final int index;
  final String title;
  final SeriesMergeSuggestion suggestion;
  final bool checked;
  final bool enabled;
  final VoidCallback onToggle;
  final VoidCallback onRename;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final theme = Theme.of(context);
    final reasonText = switch (suggestion.reason) {
      SeriesMergeReason.sameNormalizedTitle => l10n.autoOrganizeReasonTitle,
      SeriesMergeReason.bookTitleMatch => l10n.autoOrganizeReasonBook,
      SeriesMergeReason.authorPrefixMatch => l10n.autoOrganizeReasonAuthor,
    };

    return ListTile(
      key: Key('auto-organize-item-$index'),
      enabled: enabled,
      onTap: onToggle,
      leading: Checkbox(
        key: Key('auto-organize-check-$index'),
        value: checked,
        onChanged: enabled ? (bool? _) => onToggle() : null,
      ),
      title: Text(title, maxLines: 1, overflow: TextOverflow.ellipsis),
      subtitle: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Text(
            '${l10n.autoOrganizeGroupMeta(suggestion.mergedSeriesCount, suggestion.totalBooksCount)} · $reasonText',
            style: theme.textTheme.bodySmall?.copyWith(
              color: theme.colorScheme.primary,
            ),
          ),
          const SizedBox(height: AppSpacing.xxs),
          Text(
            suggestion.memberTitles.join(' · '),
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            style: theme.textTheme.bodySmall?.copyWith(
              color: theme.colorScheme.onSurfaceVariant,
            ),
          ),
        ],
      ),
      trailing: IconButton(
        key: Key('auto-organize-rename-$index'),
        tooltip: l10n.autoOrganizeEditTitle,
        onPressed: enabled ? onRename : null,
        icon: const Icon(Icons.edit_outlined, size: AppSizes.iconSm),
      ),
    );
  }
}
