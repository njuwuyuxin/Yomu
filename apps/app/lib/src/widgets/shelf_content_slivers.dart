import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';
import 'package:yomu/l10n/app_localizations.dart';
import 'package:yomu/src/data/shelf_failure.dart';
import 'package:yomu/src/data/shelf_view_options.dart';
import 'package:yomu/src/l10n/failure_text.dart';
import 'package:yomu/src/providers/library_providers.dart';
import 'package:yomu/src/providers/pinned_series_provider.dart';
import 'package:yomu/src/providers/shelf_selection_provider.dart';
import 'package:yomu/src/session/session_controller.dart';
import 'package:yomu/src/widgets/local_folder_tree_sliver.dart';
import 'package:yomu/src/widgets/local_import_options_sheet.dart';
import 'package:yomu/src/widgets/phase_fade.dart';
import 'package:yomu/src/widgets/series_shelf_tile.dart';
import 'package:yomu/src/widgets/shelf_views.dart';
import 'package:yomu_design_system/yomu_design_system.dart';
import 'package:yomu_domain/yomu_domain.dart';

/// 书架四档稳定视觉相位：只有它变了才播一次入场淡入（列表滚动、追加下一页不闪）。
String shelfPhaseOf(ShelfState state, {required bool showFolderTree}) {
  if (showFolderTree) return 'folders';
  if (state.loading && state.series.isEmpty) return 'loading';
  if (state.failure != null && state.series.isEmpty) return 'error';
  if (state.isEmpty) return 'empty';
  return 'content';
}

/// 书架主体内容区 Sliver：独立订阅置顶区与多选态，隔离重建范围，
/// 统一承接「骨架 / 错空 / 文件夹树 / 置顶区 + 网格或列表 + 分页页脚」与相变淡入。
class ShelfContentSection extends ConsumerWidget {
  const ShelfContentSection({
    required this.state,
    required this.isLocalShelf,
    required this.showFolderTree,
    required this.onRefresh,
    required this.onLoadMore,
    required this.onOpenSeries,
    super.key,
  });

  final ShelfState state;
  final bool isLocalShelf;
  final bool showFolderTree;
  final Future<void> Function() onRefresh;
  final Future<void> Function() onLoadMore;
  final Future<void> Function(Series series) onOpenSeries;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = AppLocalizations.of(context);
    final slivers = showFolderTree
        ? <Widget>[LocalFolderTreeSliver(query: state.query)]
        : _buildShelfSlivers(context, ref, l10n);

    return PhaseFade(
      phase: shelfPhaseOf(state, showFolderTree: showFolderTree),
      slivers: <Widget>[
        ...slivers,
        const SliverToBoxAdapter(
          child: SizedBox(height: AppSizes.navBarClearance),
        ),
      ],
    );
  }

  List<Widget> _buildShelfSlivers(
    BuildContext context,
    WidgetRef ref,
    AppLocalizations l10n,
  ) {
    if (state.loading && state.series.isEmpty) {
      return const <Widget>[SliverFillRemaining(child: ShelfSkeleton())];
    }

    final failure = state.failure;
    if (failure != null && state.series.isEmpty) {
      final needsSignIn = failure is AuthFailure;
      return <Widget>[
        SliverFillRemaining(
          hasScrollBody: false,
          child: StatusView(
            key: const Key('shelf-error'),
            icon: Icons.cloud_off_outlined,
            title: l10n.failureTitle(failure),
            message: l10n.failureHint(failure),
            actionLabel: needsSignIn ? l10n.signOut : l10n.retry,
            onAction: needsSignIn
                ? () => ref.read(sessionProvider.notifier).signOut()
                : () => unawaited(onRefresh()),
          ),
        ),
      ];
    }

    if (state.isEmpty) {
      return _buildEmptySlivers(context, ref, l10n);
    }

    final selection = ref.watch(shelfSelectionProvider);
    final pinned = ref.watch(pinnedSeriesProvider).value ?? const <Series>[];
    final pinnedIds = <String>{for (final series in pinned) series.id};
    final series = <Series>[
      for (final item in state.series)
        if (!pinnedIds.contains(item.id)) item,
    ];

    void toggleSelect(String seriesId) {
      unawaited(AppHaptics.selection());
      ref.read(shelfSelectionProvider.notifier).toggle(seriesId);
    }

    return <Widget>[
      if (pinned.isNotEmpty)
        ..._buildPinnedSlivers(
          context,
          l10n,
          pinned: pinned,
          selection: selection,
          onToggleSelect: toggleSelect,
        ),
      if (state.view == ShelfView.grid)
        SliverPadding(
          padding: const EdgeInsets.symmetric(horizontal: AppSpacing.md),
          sliver: SliverGrid(
            gridDelegate: shelfGridDelegate(state.coverSize),
            delegate: SliverChildBuilderDelegate((
              BuildContext context,
              int index,
            ) {
              final item = series[index];
              return SeriesShelfTile(
                series: item,
                selecting: selection.active,
                selected: selection.contains(item.id),
                onTap: () => selection.active
                    ? toggleSelect(item.id)
                    : unawaited(onOpenSeries(item)),
                onLongPress: selection.active
                    ? () => toggleSelect(item.id)
                    : null,
              );
            }, childCount: series.length),
          ),
        )
      else
        SliverList(
          delegate: SliverChildBuilderDelegate((
            BuildContext context,
            int index,
          ) {
            final item = series[index];
            return SeriesShelfRow(
              key: Key('series-${item.id}'),
              series: item,
              coverSize: state.coverSize,
              selecting: selection.active,
              selected: selection.contains(item.id),
              onTap: () => selection.active
                  ? toggleSelect(item.id)
                  : unawaited(onOpenSeries(item)),
              onLongPress: selection.active
                  ? () => toggleSelect(item.id)
                  : null,
            );
          }, childCount: series.length),
        ),
      SliverToBoxAdapter(
        child: ShelfPagingFooter(state: state, onRetry: onLoadMore),
      ),
    ];
  }

  List<Widget> _buildEmptySlivers(
    BuildContext context,
    WidgetRef ref,
    AppLocalizations l10n,
  ) {
    if (isLocalShelf && state.query.isEmpty) {
      return <Widget>[
        SliverFillRemaining(
          hasScrollBody: false,
          child: Center(
            child: Padding(
              padding: const EdgeInsets.all(AppSpacing.xl),
              child: Column(
                key: const Key('shelf-local-onboarding'),
                mainAxisSize: MainAxisSize.min,
                children: <Widget>[
                  StatusView(
                    icon: Icons.auto_stories_outlined,
                    title: l10n.localEmptyShelfTitle,
                    message: l10n.localEmptyShelfHint,
                    actionLabel: l10n.importComics,
                    onAction: () =>
                        unawaited(showLocalImportOptionsSheet(context, ref)),
                  ),
                  if (GoRouter.maybeOf(context) != null) ...<Widget>[
                    const SizedBox(height: AppSpacing.sm),
                    TextButton.icon(
                      key: const Key('shelf-connect-komga-button'),
                      onPressed: () => unawaited(context.push('/connect')),
                      icon: const Icon(
                        Icons.cloud_outlined,
                        size: AppSizes.iconSm,
                      ),
                      label: Text(l10n.connectKomgaOptional),
                    ),
                  ],
                ],
              ),
            ),
          ),
        ),
      ];
    }
    return <Widget>[
      SliverFillRemaining(
        hasScrollBody: false,
        child: StatusView(
          key: const Key('shelf-empty'),
          icon: Icons.auto_stories_outlined,
          title: state.query.isEmpty ? l10n.noSeriesYet : l10n.noMatches,
          message: state.query.isEmpty
              ? l10n.emptyShelfHint
              : l10n.noSearchMatchesHint,
        ),
      ),
    ];
  }

  List<Widget> _buildPinnedSlivers(
    BuildContext context,
    AppLocalizations l10n, {
    required List<Series> pinned,
    required ShelfSelectionState selection,
    required ValueChanged<String> onToggleSelect,
  }) => <Widget>[
    SliverToBoxAdapter(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(
          AppSpacing.md,
          AppSpacing.sm,
          AppSpacing.md,
          AppSpacing.xs,
        ),
        child: Row(
          children: <Widget>[
            Icon(
              Icons.push_pin,
              size: AppSizes.iconSm,
              color: Theme.of(context).colorScheme.onSurfaceVariant,
            ),
            const SizedBox(width: AppSpacing.xs),
            Text(
              l10n.pinned,
              key: const Key('shelf-pinned-header'),
              style: Theme.of(context).textTheme.labelLarge,
            ),
          ],
        ),
      ),
    ),
    SliverPadding(
      padding: const EdgeInsets.symmetric(horizontal: AppSpacing.md),
      sliver: SliverGrid(
        gridDelegate: shelfGridDelegate(state.coverSize),
        delegate: SliverChildBuilderDelegate((BuildContext context, int index) {
          final item = pinned[index];
          return SeriesShelfTile(
            series: item,
            selecting: selection.active,
            selected: selection.contains(item.id),
            onTap: () => selection.active
                ? onToggleSelect(item.id)
                : unawaited(onOpenSeries(item)),
            onLongPress: selection.active
                ? () => onToggleSelect(item.id)
                : null,
          );
        }, childCount: pinned.length),
      ),
    ),
    const SliverToBoxAdapter(child: SizedBox(height: AppSpacing.md)),
  ];
}
