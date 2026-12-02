import 'package:material_ui/material_ui.dart';
import 'package:yomu/l10n/app_localizations.dart';
import 'package:yomu/src/l10n/import_failure_text.dart';
import 'package:yomu/src/providers/local_scan_log_provider.dart';
import 'package:yomu_design_system/yomu_design_system.dart';

/// 「扫描详情」里的一行：状态图标 + 文件名 + 相对路径 + 失败原因。
class LocalScanLogRow extends StatelessWidget {
  const LocalScanLogRow({
    required this.entry,
    required this.showRoot,
    super.key,
  });

  final ExternalScanEvent entry;

  /// 本次扫描涉及多个挂载根时，在路径前带上根名，避免同名文件分不清。
  final bool showRoot;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final theme = Theme.of(context);
    final typography = AppTypography.of(context);
    final scheme = theme.colorScheme;
    final status = _statusOf(l10n, entry.kind);
    final statusColor = switch (entry.kind) {
      ExternalScanEventKind.added => scheme.primary,
      ExternalScanEventKind.updated => scheme.tertiary,
      ExternalScanEventKind.failed => scheme.error,
      ExternalScanEventKind.skipped ||
      ExternalScanEventKind.removed => scheme.onSurfaceVariant,
    };
    final location = _locationOf(entry, showRoot);
    final reason = entry.isFailure
        ? l10n.importFailureReasonText(
            entry.name,
            entry.reason ?? ImportFailureReason.unknown,
          )
        : null;

    return Padding(
      padding: const EdgeInsets.symmetric(
        horizontal: AppSpacing.md,
        vertical: AppSpacing.sm,
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Padding(
            padding: const EdgeInsets.only(top: AppSpacing.xxs),
            child: Icon(
              _iconOf(entry.kind),
              size: AppSizes.iconMd,
              color: statusColor,
            ),
          ),
          const SizedBox(width: AppSpacing.sm),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: <Widget>[
                    Expanded(
                      child: Text(
                        entry.name.isEmpty ? l10n.localLibrary : entry.name,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: typography.headline,
                      ),
                    ),
                    const SizedBox(width: AppSpacing.sm),
                    Text(
                      status,
                      style: typography.label.copyWith(color: statusColor),
                    ),
                  ],
                ),
                if (location != null) ...<Widget>[
                  const SizedBox(height: AppSpacing.xxs),
                  Text(
                    location,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: typography.caption.copyWith(
                      color: scheme.onSurfaceVariant,
                    ),
                  ),
                ],
                if (reason != null) ...<Widget>[
                  const SizedBox(height: AppSpacing.xs),
                  Text(
                    reason,
                    maxLines: 3,
                    overflow: TextOverflow.ellipsis,
                    style: typography.caption.copyWith(color: scheme.error),
                  ),
                ],
              ],
            ),
          ),
        ],
      ),
    );
  }

  String? _locationOf(ExternalScanEvent entry, bool showRoot) {
    final path = entry.relativePath;
    final hasPath = path.isNotEmpty && path != entry.name;
    if (showRoot && entry.rootName.isNotEmpty) {
      return hasPath ? '${entry.rootName} · $path' : entry.rootName;
    }
    return hasPath ? path : null;
  }

  static String _statusOf(AppLocalizations l10n, ExternalScanEventKind kind) =>
      switch (kind) {
        ExternalScanEventKind.added => l10n.scanDetailEntryAdded,
        ExternalScanEventKind.updated => l10n.scanDetailEntryUpdated,
        ExternalScanEventKind.skipped => l10n.scanDetailEntrySkipped,
        ExternalScanEventKind.failed => l10n.scanDetailEntryFailed,
        ExternalScanEventKind.removed => l10n.scanDetailEntryRemoved,
      };

  static IconData _iconOf(ExternalScanEventKind kind) => switch (kind) {
    ExternalScanEventKind.added => Icons.add_circle_outline,
    ExternalScanEventKind.updated => Icons.sync,
    ExternalScanEventKind.skipped => Icons.remove_circle_outline,
    ExternalScanEventKind.failed => Icons.error_outline,
    ExternalScanEventKind.removed => Icons.delete_outline,
  };
}
