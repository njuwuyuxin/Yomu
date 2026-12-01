import 'package:material_ui/material_ui.dart';
import 'package:yomu/src/data/logging/log_entry.dart';
import 'package:yomu_design_system/yomu_design_system.dart';

/// 诊断日志预览区里的单条日志行（含级别语义色、UTC 时间戳与脱敏正文）。
class DiagnosticLogTile extends StatelessWidget {
  const DiagnosticLogTile({super.key, required this.entry});

  final AppLogEntry entry;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final typography = AppTypography.of(context);
    final levelColor = switch (entry.level) {
      AppLogLevel.error || AppLogLevel.fatal => theme.colorScheme.error,
      AppLogLevel.warning => theme.colorScheme.tertiary,
      AppLogLevel.info ||
      AppLogLevel.debug => theme.colorScheme.onSurfaceVariant,
    };
    final utc = entry.timestamp.toUtc();
    String pad(int value) => value.toString().padLeft(2, '0');
    final timeLabel =
        '${pad(utc.hour)}:${pad(utc.minute)}:${pad(utc.second)} UTC';
    final detail = entry.error == null || entry.error!.isEmpty
        ? entry.message
        : '${entry.message}\n${entry.error}';

    return Padding(
      padding: const EdgeInsets.symmetric(
        horizontal: AppSpacing.md,
        vertical: AppSpacing.sm,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Row(
            children: <Widget>[
              Text(
                '[${entry.level.shortTag}] ${entry.tag}',
                style: typography.label.copyWith(color: levelColor),
              ),
              const SizedBox(width: AppSpacing.sm),
              Expanded(
                child: Text(
                  timeLabel,
                  textAlign: TextAlign.end,
                  style: typography.caption.copyWith(
                    color: theme.colorScheme.onSurfaceVariant,
                    fontFeatures: AppTypography.tabularFigures,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: AppSpacing.xs),
          Text(
            detail,
            maxLines: 4,
            overflow: TextOverflow.ellipsis,
            style: typography.caption,
          ),
        ],
      ),
    );
  }
}
