import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';
import 'package:yomu/l10n/app_localizations.dart';
import 'package:yomu/src/data/action_result.dart';
import 'package:yomu/src/data/shelf_view_options.dart';
import 'package:yomu/src/providers/active_source_provider.dart';
import 'package:yomu/src/providers/library_providers.dart';
import 'package:yomu/src/providers/local_folder_tree_provider.dart';
import 'package:yomu/src/providers/shelf_batch_controller.dart';
import 'package:yomu/src/providers/shelf_selection_provider.dart';
import 'package:yomu/src/screens/series_detail_args.dart';
import 'package:yomu/src/widgets/action_feedback.dart';
import 'package:yomu/src/widgets/collection_picker_sheet.dart';
import 'package:yomu/src/widgets/local_delete_dialog.dart';
import 'package:yomu/src/widgets/local_metadata_sheets.dart';
import 'package:yomu/src/widgets/offline_banner.dart';
import 'package:yomu/src/widgets/shelf_active_filters.dart';
import 'package:yomu/src/widgets/shelf_content_slivers.dart';
import 'package:yomu/src/widgets/shelf_header_bar.dart';
import 'package:yomu/src/widgets/shelf_pinch_detector.dart';
import 'package:yomu/src/widgets/shelf_selection_info_bar.dart';
import 'package:yomu/src/widgets/shelf_side_rail.dart';
import 'package:yomu/src/widgets/shelf_views.dart';
import 'package:yomu/src/widgets/source_group_bar.dart';
import 'package:yomu_design_system/yomu_design_system.dart';
import 'package:yomu_domain/yomu_domain.dart';

/// 书架页：顶部钉住液态玻璃标题栏 + 筛选栏 + 独立 [ShelfContentSection]。
///
/// 状态机在 [ShelfController]，批量操作在 [ShelfBatchController]，
/// 主体内容渲染在 [ShelfContentSection]，页面层仅负责整页布局与用户确认转接。
class LibraryScreen extends ConsumerStatefulWidget {
  const LibraryScreen({super.key});

  @override
  ConsumerState<LibraryScreen> createState() => _LibraryScreenState();
}

class _LibraryScreenState extends ConsumerState<LibraryScreen> {
  /// 距底部还有多少像素就开始预取下一页。太大浪费流量，太小时用户会感到"卡一下"。
  static const double _prefetchExtent = 600;

  final TextEditingController _searchController = TextEditingController();

  @override
  void dispose() {
    _searchController.dispose();
    super.dispose();
  }

  Future<void> _refresh() {
    // "正在读"页也读 ondeck：刷新书架时顺手让它重新取（两页共享同一份数据）；
    // 同时失效已缓存的系列详情与分卷列表，避免服务端新增卷后进详情页还看到旧缓存。
    ref.invalidate(ondeckProvider);
    ref.invalidate(seriesDetailProvider);
    ref.invalidate(seriesBooksProvider);
    return ref.read(shelfProvider.notifier).refresh();
  }

  /// 双指捏合换封面档位（UI-P2-7）。只在网格视图生效；到顶/到底不循环。
  void _pinchCover(int delta) {
    final state = ref.read(shelfProvider);
    const values = ShelfCoverSize.values;
    final current = values.indexOf(state.coverSize);
    final next = (current + delta).clamp(0, values.length - 1);
    if (next == current) return;
    unawaited(AppHaptics.selection());
    ref.read(shelfProvider.notifier).setCoverSize(values[next]);
  }

  Future<void> _openSeries(Series series) async {
    final query = '?source=${Uri.encodeComponent(series.sourceKey)}';
    await context.push(
      '/series/${series.id}$query',
      extra: SeriesDetailArgs(sourceKey: series.sourceKey),
    );
    await ref.read(shelfProvider.notifier).refreshInPlace();
  }

  Future<void> _markSelected({required bool read}) async {
    final outcome = await ref
        .read(shelfBatchControllerProvider.notifier)
        .markSelected(read: read);
    if (outcome == null || !mounted) return;
    final l10n = AppLocalizations.of(context);
    showActionSnackBar(
      ScaffoldMessenger.maybeOf(context),
      outcome.failed == 0
          ? (read
                ? l10n.batchMarkedRead(outcome.total)
                : l10n.batchMarkedUnread(outcome.total))
          : l10n.batchPartialDone(outcome.succeeded, outcome.failed),
    );
  }

  Future<void> _addSelectedToCollection() async {
    final ids = ref.read(shelfSelectionProvider).ids.toList(growable: false);
    if (ids.isEmpty || ref.read(shelfBatchControllerProvider)) return;
    final sourceKey = ref.read(activeSourceProvider).sourceKey;
    final changed = await showCollectionPickerSheet(
      context,
      seriesIds: ids,
      sourceKey: sourceKey,
    );
    if (changed && mounted) {
      ref.read(shelfSelectionProvider.notifier).exit();
    }
  }

  Future<void> _mergeSelectedLocal(List<Series> shelfSeries) async {
    final ids = ref.read(shelfSelectionProvider).ids.toList(growable: false);
    if (ids.length < 2 || ref.read(shelfBatchControllerProvider)) return;
    var defaultTitle = '';
    for (final s in shelfSeries) {
      if (s.id == ids.first) {
        defaultTitle = s.title;
        break;
      }
    }
    final merged = await showMergeLocalSeriesDialog(
      context,
      ref,
      selectedIds: ids,
      defaultTitle: defaultTitle,
    );
    if (merged && mounted) {
      ref.read(shelfSelectionProvider.notifier).exit();
    }
  }

  Future<void> _deleteSelectedLocal() async {
    final count = ref.read(shelfSelectionProvider).ids.length;
    if (count == 0 || ref.read(shelfBatchControllerProvider)) return;
    final confirmed = await confirmDeleteLocalItems(context, count: count);
    if (!confirmed || !mounted) return;
    final result = await ref
        .read(shelfBatchControllerProvider.notifier)
        .deleteSelectedLocal();
    if (!mounted || result == null) return;
    if (result case ActionFailure<int>(:final failure)) {
      showFailureSnackBar(
        ScaffoldMessenger.maybeOf(context),
        AppLocalizations.of(context),
        failure,
      );
    }
  }

  /// 是否走平板两栏布局（PLT-01）：只在 `WindowSizeClass.expanded` 下。
  WindowSizeClass _sizeClass(BuildContext context) =>
      WindowSizeClass.of(MediaQuery.sizeOf(context).width);

  @override
  Widget build(BuildContext context) {
    final motion = AppMotion.of(context);
    final sizeClass = _sizeClass(context);
    final state = ref.watch(shelfProvider);
    final controller = ref.read(shelfProvider.notifier);
    final selection = ref.watch(shelfSelectionProvider);
    final selecting = ref.read(shelfSelectionProvider.notifier);
    final batchBusy = ref.watch(shelfBatchControllerProvider);
    final activeSource = ref.watch(activeSourceProvider);
    final isLocalShelf = activeSource.capabilities.canImportLocalFiles;
    final browseMode = isLocalShelf
        ? ref.watch(localShelfBrowseModeProvider)
        : LocalShelfBrowseMode.series;
    final folderPath = ref.watch(localFolderBreadcrumbProvider);
    final canGoUpFolder =
        isLocalShelf &&
        browseMode == LocalShelfBrowseMode.folders &&
        folderPath.isNotEmpty;
    final showFolderTree =
        isLocalShelf &&
        !selection.active &&
        browseMode == LocalShelfBrowseMode.folders &&
        state.series.isNotEmpty;
    final allSelected =
        state.series.isNotEmpty && selection.ids.length == state.series.length;

    final content = Scaffold(
      body: Row(
        children: <Widget>[
          if (sizeClass == WindowSizeClass.expanded) const ShelfSideRail(),
          Expanded(
            child: GlassPageBackground(
              child: Stack(
                children: <Widget>[
                  RefreshIndicator(
                    edgeOffset:
                        MediaQuery.paddingOf(context).top +
                        AppSizes.glassHeaderClearance,
                    onRefresh: _refresh,
                    child: NotificationListener<ScrollNotification>(
                      onNotification: (ScrollNotification notification) {
                        if (state.hasMore &&
                            notification.metrics.extentAfter <
                                _prefetchExtent) {
                          unawaited(controller.loadMore());
                        }
                        return false;
                      },
                      child: ShelfPinchDetector(
                        enabled:
                            state.view == ShelfView.grid &&
                            state.series.isNotEmpty,
                        onPinch: _pinchCover,
                        child: CustomScrollView(
                          key: const Key('shelf-scroll'),
                          physics: const AlwaysScrollableScrollPhysics(),
                          slivers: <Widget>[
                            GlassHeaderSliver(
                              header: GlassHeader(
                                bar: ShelfHeaderBar(
                                  selecting: selection.active,
                                  selectedCount: selection.ids.length,
                                  batchBusy: batchBusy,
                                  searchController: _searchController,
                                  onSearchChanged: controller.search,
                                  onEnterSelection: selecting.enter,
                                  onExitSelection: selecting.exit,
                                  onMarkRead: () => _markSelected(read: true),
                                  onMarkUnread: () =>
                                      _markSelected(read: false),
                                  onAddToCollection: _addSelectedToCollection,
                                ),
                              ),
                            ),
                            SliverToBoxAdapter(
                              child: SourceGroupBar(
                                showLocalImport:
                                    isLocalShelf &&
                                    !selection.active &&
                                    state.series.isNotEmpty,
                              ),
                            ),
                            const SliverToBoxAdapter(
                              child: LocalImportProgressBanner(),
                            ),
                            SliverToBoxAdapter(
                              child: ShelfSelectionInfoBar(
                                active: selection.active,
                                selectedCount: selection.ids.length,
                                allSelected: allSelected,
                                motion: motion,
                                onSelectAll: () => selecting.selectAll(
                                  state.series.map((Series s) => s.id),
                                ),
                                onMergeSelected:
                                    isLocalShelf && selection.ids.length >= 2
                                    ? () => _mergeSelectedLocal(state.series)
                                    : null,
                                onDeleteSelected:
                                    isLocalShelf && selection.ids.isNotEmpty
                                    ? _deleteSelectedLocal
                                    : null,
                              ),
                            ),
                            SliverToBoxAdapter(
                              child: LibraryFilterBar(
                                selected: state.libraryId,
                                onSelected: controller.selectLibrary,
                              ),
                            ),
                            const SliverToBoxAdapter(
                              child: ShelfActiveFilters(),
                            ),
                            const SliverToBoxAdapter(
                              child: SizedBox(height: AppSpacing.sm),
                            ),
                            ShelfContentSection(
                              state: state,
                              isLocalShelf: isLocalShelf,
                              showFolderTree: showFolderTree,
                              onRefresh: _refresh,
                              onLoadMore: controller.loadMore,
                              onOpenSeries: _openSeries,
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                  if (activeSource.capabilities.showsNetworkOfflineBanner)
                    OfflineOverlay(onRetry: () => unawaited(_refresh())),
                ],
              ),
            ),
          ),
        ],
      ),
    );

    return PopScope(
      canPop: !canGoUpFolder,
      onPopInvokedWithResult: (bool didPop, Object? _) {
        if (didPop || !canGoUpFolder) return;
        ref.read(localFolderBreadcrumbProvider.notifier).popOne();
      },
      child: content,
    );
  }
}
