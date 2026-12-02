import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';
import 'package:yomu/l10n/app_localizations.dart';
import 'package:yomu/src/providers/local_scan_log_provider.dart';
import 'package:yomu/src/widgets/local_scan_log_row.dart';
import 'package:yomu/src/widgets/local_scan_summary_card.dart';
import 'package:yomu_design_system/yomu_design_system.dart';

/// 扫描详情页的筛选维度。
enum ScanLogFilter { all, imported, failed }

/// 「扫描详情」：实时追加每条文件的处理结果，失败时给出文件名与结构化原因。
///
/// 数据源是 [localScanLogProvider]；扫描进行中页面可随时打开，新记录会持续追加。
class LocalScanDetailScreen extends ConsumerStatefulWidget {
  const LocalScanDetailScreen({super.key});

  @override
  ConsumerState<LocalScanDetailScreen> createState() =>
      _LocalScanDetailScreenState();
}

class _LocalScanDetailScreenState extends ConsumerState<LocalScanDetailScreen> {
  final ScrollController _scroll = ScrollController();
  ScanLogFilter _filter = ScanLogFilter.all;

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final state = ref.watch(localScanLogProvider);
    ref.listen<int>(
      localScanLogProvider.select((LocalScanLogState s) => s.entries.length),
      (int? previous, int next) {
        if (next <= (previous ?? 0) || !_scroll.hasClients) return;
        final position = _scroll.position;
        if (position.maxScrollExtent - position.pixels >
            AppSizes.navBarClearance) {
          return;
        }
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (!mounted || !_scroll.hasClients) return;
          _scroll.jumpTo(_scroll.position.maxScrollExtent);
        });
      },
    );

    final entries = _visibleEntries(state);
    final showRoot = state.roots.length > 1;

    return Scaffold(
      body: GlassPageBackground(
        child: CustomScrollView(
          key: const Key('scan-detail-scroll'),
          controller: _scroll,
          slivers: <Widget>[
            GlassHeaderSliver(
              header: GlassHeader(
                leading: GlassIconButton(
                  key: const Key('scan-detail-back'),
                  icon: Icons.chevron_left,
                  label: MaterialLocalizations.of(context).backButtonTooltip,
                  onPressed: () {
                    if (Navigator.of(context).canPop()) context.pop();
                  },
                ),
                title: Text(
                  l10n.scanDetailTitle,
                  style: AppTypography.of(context).headline,
                ),
              ),
            ),
            if (!state.hasRun)
              SliverFillRemaining(
                hasScrollBody: false,
                child: _EmptyScanLog(
                  title: l10n.scanDetailEmpty,
                  icon: Icons.playlist_add_check_circle_outlined,
                ),
              )
            else ...<Widget>[
              SliverToBoxAdapter(child: LocalScanSummaryCard(state: state)),
              SliverToBoxAdapter(
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(
                    AppSpacing.md,
                    AppSpacing.md,
                    AppSpacing.md,
                    AppSpacing.sm,
                  ),
                  child: GlassSegmentedControl<ScanLogFilter>(
                    key: const Key('scan-detail-filter'),
                    segments: <GlassSegment<ScanLogFilter>>[
                      GlassSegment<ScanLogFilter>(
                        value: ScanLogFilter.all,
                        label: l10n.scanDetailFilterAll,
                        key: const Key('scan-detail-filter-all'),
                      ),
                      GlassSegment<ScanLogFilter>(
                        value: ScanLogFilter.imported,
                        label: l10n.scanDetailFilterImported,
                        key: const Key('scan-detail-filter-imported'),
                      ),
                      GlassSegment<ScanLogFilter>(
                        value: ScanLogFilter.failed,
                        label: l10n.scanDetailFilterFailed,
                        key: const Key('scan-detail-filter-failed'),
                      ),
                    ],
                    selected: _filter,
                    onSelected: (ScanLogFilter value) =>
                        setState(() => _filter = value),
                  ),
                ),
              ),
              if (_noteFor(state) case final String note)
                SliverToBoxAdapter(
                  child: Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: AppSpacing.md,
                      vertical: AppSpacing.xs,
                    ),
                    child: Text(
                      note,
                      style: AppTypography.of(context).caption.copyWith(
                        color: Theme.of(context).colorScheme.onSurfaceVariant,
                      ),
                    ),
                  ),
                ),
              if (entries.isEmpty)
                SliverToBoxAdapter(
                  child: Padding(
                    padding: const EdgeInsets.all(AppSpacing.lg),
                    child: _EmptyScanLog(
                      title: l10n.scanDetailEmptyFiltered,
                      icon: Icons.inbox_outlined,
                    ),
                  ),
                )
              else
                SliverPadding(
                  padding: const EdgeInsets.only(
                    left: AppSpacing.md,
                    right: AppSpacing.md,
                    top: AppSpacing.xs,
                    bottom: AppSizes.navBarClearance,
                  ),
                  sliver: SliverList.builder(
                    itemCount: entries.length,
                    itemBuilder: (BuildContext context, int index) => Material(
                      key: Key('scan-log-row-$index'),
                      color: Theme.of(context).colorScheme.surfaceContainerLow,
                      child: Column(
                        children: <Widget>[
                          LocalScanLogRow(
                            entry: entries[index],
                            showRoot: showRoot,
                          ),
                          if (index != entries.length - 1)
                            Divider(
                              height: AppSizes.hairline,
                              thickness: AppSizes.hairline,
                              indent: AppSpacing.md,
                              color: Theme.of(context)
                                  .colorScheme
                                  .outlineVariant
                                  .withValues(alpha: 0.5),
                            ),
                        ],
                      ),
                    ),
                  ),
                ),
              const SliverToBoxAdapter(child: SizedBox(height: AppSpacing.md)),
            ],
          ],
        ),
      ),
    );
  }

  List<ExternalScanEvent> _visibleEntries(LocalScanLogState state) =>
      switch (_filter) {
        ScanLogFilter.all => state.entries,
        ScanLogFilter.imported =>
          state.entries
              .where((ExternalScanEvent event) => event.isImported)
              .toList(growable: false),
        ScanLogFilter.failed => state.failures,
      };

  String? _noteFor(LocalScanLogState state) {
    final l10n = AppLocalizations.of(context);
    if (_filter == ScanLogFilter.failed &&
        state.failed > state.failures.length) {
      return l10n.scanDetailFailuresTruncated(state.failures.length);
    }
    if (_filter == ScanLogFilter.all && state.omittedEntries > 0) {
      return l10n.scanDetailOmittedEntries(state.omittedEntries);
    }
    return null;
  }
}

class _EmptyScanLog extends StatelessWidget {
  const _EmptyScanLog({required this.title, required this.icon});

  final String title;
  final IconData icon;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(AppSpacing.xl),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            Icon(icon, size: AppSizes.iconLg, color: theme.colorScheme.outline),
            const SizedBox(height: AppSpacing.sm),
            Text(
              title,
              textAlign: TextAlign.center,
              style: AppTypography.of(context).body
                  .copyWith(color: theme.colorScheme.onSurfaceVariant),
            ),
          ],
        ),
      ),
    );
  }
}
