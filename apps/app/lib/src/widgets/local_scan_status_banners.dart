import 'package:material_ui/material_ui.dart';
import 'package:yomu/l10n/app_localizations.dart';
import 'package:yomu/src/data/shelf_failure.dart';
import 'package:yomu/src/l10n/failure_text.dart';
import 'package:yomu/src/l10n/import_failure_text.dart';
import 'package:yomu/src/providers/local_library_center_provider.dart';
import 'package:yomu/src/widgets/remote_directory_picker_sheet.dart';
import 'package:yomu_design_system/yomu_design_system.dart';
import 'package:yomu_platform/yomu_platform.dart';

/// 扫描进行中进度横幅（含取消按钮，支持中断慢速网络挂载目录扫描）。
class LocalScanProgressBanner extends StatelessWidget {
  const LocalScanProgressBanner({
    required this.state,
    required this.l10n,
    required this.onCancel,
    required this.onDetails,
    super.key,
  });

  final LocalLibraryScanState state;
  final AppLocalizations l10n;
  final VoidCallback onCancel;
  final VoidCallback onDetails;

  @override
  Widget build(BuildContext context) {
    final progress = state.total > 0 ? state.scanned / state.total : null;
    final label = state.currentRootName.isEmpty
        ? l10n.localLibrary
        : state.currentRootName;
    return Padding(
      padding: const EdgeInsets.fromLTRB(
        AppSpacing.md,
        AppSpacing.sm,
        AppSpacing.md,
        0,
      ),
      child: GlassSurface(
        key: const Key('local-center-scan-progress'),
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
                  Expanded(
                    child: Text(
                      l10n.localCenterScanning(
                        label,
                        state.scanned,
                        state.total,
                      ),
                      style: AppTypography.of(context).body,
                    ),
                  ),
                  _ScanDetailsButton(
                    key: const Key('local-center-scan-details'),
                    label: l10n.localCenterScanDetails,
                    onPressed: onDetails,
                  ),
                  TextButton(
                    key: const Key('local-center-cancel-scan'),
                    onPressed: state.cancelling ? null : onCancel,
                    child: Text(
                      state.cancelling
                          ? l10n.localCenterCancelling
                          : l10n.localCenterCancelScan,
                    ),
                  ),
                ],
              ),
              const SizedBox(height: AppSpacing.xs),
              LinearProgressIndicator(value: progress),
            ],
          ),
        ),
      ),
    );
  }
}

/// 扫描完成摘要横幅（含取消提示与失败统计）。
class LocalScanSummaryBanner extends StatelessWidget {
  const LocalScanSummaryBanner({
    required this.summary,
    required this.l10n,
    required this.onDetails,
    super.key,
  });

  final ExternalScanSummary summary;
  final AppLocalizations l10n;
  final VoidCallback onDetails;

  @override
  Widget build(BuildContext context) {
    final hasFailures = summary.failed > 0;
    final text = summary.cancelled
        ? l10n.localCenterScanCancelled
        : hasFailures
        ? l10n.localCenterScanResultWithFailures(
            summary.added,
            summary.updated,
            summary.skipped,
            summary.removed,
            summary.failed,
          )
        : l10n.localCenterScanResult(
            summary.added,
            summary.updated,
            summary.skipped,
            summary.removed,
          );
    // 失败明细：只说第一本的**真实原因**，其余给个数量，别再笼统写"检查权限"。
    final firstFailure = summary.failures.isEmpty
        ? null
        : summary.failures.first;
    final detail = firstFailure == null
        ? null
        : l10n.importFailureReasonText(firstFailure.name, firstFailure.reason);
    return Padding(
      padding: const EdgeInsets.fromLTRB(
        AppSpacing.md,
        AppSpacing.sm,
        AppSpacing.md,
        0,
      ),
      child: GlassSurface(
        key: const Key('local-center-scan-summary'),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(AppRadii.md),
        ),
        child: Padding(
          padding: const EdgeInsets.all(AppSpacing.sm),
          child: Row(
            children: <Widget>[
              Icon(
                hasFailures || summary.cancelled || summary.incomplete
                    ? Icons.warning_amber_rounded
                    : Icons.check_circle_outline,
                size: AppSizes.iconMd,
              ),
              const SizedBox(width: AppSpacing.sm),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: <Widget>[
                    Text(text, style: Theme.of(context).textTheme.bodySmall),
                    if (detail != null) ...<Widget>[
                      const SizedBox(height: AppSpacing.xs),
                      Text(
                        detail,
                        style: Theme.of(context).textTheme.bodySmall,
                      ),
                    ],
                  ],
                ),
              ),
              _ScanDetailsButton(
                key: const Key('local-center-scan-details-summary'),
                label: l10n.localCenterScanDetails,
                onPressed: onDetails,
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// 扫描错误提示横幅（支持按 [ExternalRootErrorKind] 或 [ShelfFailureKind] 给出本地化可操作故障说明）。
class LocalScanErrorBanner extends StatelessWidget {
  const LocalScanErrorBanner({
    required this.l10n,
    required this.onDetails,
    this.errorKind,
    this.failureKind,
    super.key,
  });

  final AppLocalizations l10n;
  final ExternalRootErrorKind? errorKind;
  final ShelfFailureKind? failureKind;
  final VoidCallback onDetails;

  @override
  Widget build(BuildContext context) {
    final message = errorKind != null
        ? remoteMountErrorText(l10n, errorKind!)
        : (failureKind != null && failureKind != ShelfFailureKind.unexpected)
        ? l10n.failureTitle(failureKind!)
        : l10n.localCenterScanFailed;
    return Padding(
      padding: const EdgeInsets.fromLTRB(
        AppSpacing.md,
        AppSpacing.sm,
        AppSpacing.md,
        0,
      ),
      child: GlassSurface(
        key: const Key('local-center-scan-error'),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(AppRadii.md),
        ),
        child: Padding(
          padding: const EdgeInsets.all(AppSpacing.sm),
          child: Row(
            children: <Widget>[
              const Icon(Icons.error_outline, size: AppSizes.iconMd),
              const SizedBox(width: AppSpacing.sm),
              Expanded(
                child: Text(
                  message,
                  style: Theme.of(context).textTheme.bodySmall,
                ),
              ),
              _ScanDetailsButton(
                key: const Key('local-center-scan-details-error'),
                label: l10n.localCenterScanDetails,
                onPressed: onDetails,
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// 横幅里的「详细信息」小字入口。
class _ScanDetailsButton extends StatelessWidget {
  const _ScanDetailsButton({
    required this.label,
    required this.onPressed,
    super.key,
  });

  final String label;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) => TextButton(
    style: TextButton.styleFrom(
      minimumSize: Size.zero,
      padding: const EdgeInsets.symmetric(
        horizontal: AppSpacing.sm,
        vertical: AppSpacing.xxs,
      ),
      tapTargetSize: MaterialTapTargetSize.shrinkWrap,
      visualDensity: VisualDensity.compact,
    ),
    onPressed: onPressed,
    child: Text(label, style: Theme.of(context).textTheme.labelMedium),
  );
}
