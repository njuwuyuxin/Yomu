import 'package:material_ui/material_ui.dart';
import 'package:yomu/l10n/app_localizations.dart';
import 'package:yomu/src/providers/local_scan_log_provider.dart';
import 'package:yomu/src/widgets/remote_directory_picker_sheet.dart';
import 'package:yomu_design_system/yomu_design_system.dart';

/// 「扫描详情」顶部的状态 / 进度 / 计数卡片。
class LocalScanSummaryCard extends StatelessWidget {
  const LocalScanSummaryCard({required this.state, super.key});

  final LocalScanLogState state;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final theme = Theme.of(context);
    final typography = AppTypography.of(context);
    final scheme = theme.colorScheme;
    final statusColor = switch (state.status) {
      LocalScanLogStatus.failed => scheme.error,
      LocalScanLogStatus.cancelled => scheme.onSurfaceVariant,
      LocalScanLogStatus.running => scheme.primary,
      LocalScanLogStatus.completed ||
      LocalScanLogStatus.idle => scheme.onSurfaceVariant,
    };
    final statusText = switch (state.status) {
      LocalScanLogStatus.idle => l10n.localCenterScanFailed,
      LocalScanLogStatus.running => l10n.scanDetailStatusRunning,
      LocalScanLogStatus.completed => l10n.scanDetailStatusCompleted,
      LocalScanLogStatus.cancelled => l10n.scanDetailStatusCancelled,
      LocalScanLogStatus.failed => l10n.scanDetailStatusFailed,
    };
    final statusIcon = switch (state.status) {
      LocalScanLogStatus.idle => Icons.hourglass_empty,
      LocalScanLogStatus.running => Icons.hourglass_top,
      LocalScanLogStatus.completed => Icons.check_circle_outline,
      LocalScanLogStatus.cancelled => Icons.cancel_outlined,
      LocalScanLogStatus.failed => Icons.error_outline,
    };
    final errorText = state.errorKind != null
        ? remoteMountErrorText(l10n, state.errorKind!)
        : state.status == LocalScanLogStatus.failed
        ? l10n.localCenterScanFailed
        : null;
    final progress = state.total > 0
        ? state.scanned / state.total
        : state.isRunning
        ? null
        : 1.0;

    return Padding(
      padding: const EdgeInsets.fromLTRB(
        AppSpacing.md,
        AppSpacing.sm,
        AppSpacing.md,
        0,
      ),
      child: GlassSurface(
        key: const Key('scan-detail-summary'),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(AppRadii.md),
        ),
        child: Padding(
          padding: const EdgeInsets.all(AppSpacing.md),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              Row(
                children: <Widget>[
                  Icon(statusIcon, size: AppSizes.iconMd, color: statusColor),
                  const SizedBox(width: AppSpacing.sm),
                  Text(statusText, style: typography.headline),
                  const Spacer(),
                  if (state.currentRootName.isNotEmpty)
                    Flexible(
                      child: Text(
                        state.currentRootName,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        textAlign: TextAlign.end,
                        style: typography.caption.copyWith(
                          color: scheme.onSurfaceVariant,
                        ),
                      ),
                    ),
                ],
              ),
              const SizedBox(height: AppSpacing.sm),
              LinearProgressIndicator(value: progress),
              if (state.total > 0) ...<Widget>[
                const SizedBox(height: AppSpacing.xs),
                Text(
                  l10n.scanDetailProgress(state.scanned, state.total),
                  style: typography.caption.copyWith(
                    color: scheme.onSurfaceVariant,
                    fontFeatures: AppTypography.tabularFigures,
                  ),
                ),
              ],
              const SizedBox(height: AppSpacing.xs),
              Text(
                l10n.scanDetailCounts(
                  state.added,
                  state.updated,
                  state.skipped,
                  state.removed,
                  state.failed,
                ),
                style: typography.caption,
              ),
              if (state.isRunning) ...<Widget>[
                const SizedBox(height: AppSpacing.xs),
                Text(
                  l10n.scanDetailLogHint,
                  style: typography.caption.copyWith(
                    color: scheme.onSurfaceVariant,
                  ),
                ),
              ],
              if (errorText != null) ...<Widget>[
                const SizedBox(height: AppSpacing.xs),
                Text(
                  errorText,
                  style: typography.caption.copyWith(color: scheme.error),
                ),
              ],
              if (state.incomplete) ...<Widget>[
                const SizedBox(height: AppSpacing.xs),
                Text(
                  l10n.remoteMountErrorIncomplete,
                  style: typography.caption.copyWith(color: scheme.tertiary),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}
