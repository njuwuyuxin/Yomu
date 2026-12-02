import 'package:material_ui/material_ui.dart';
import 'package:yomu/l10n/app_localizations.dart';
import 'package:yomu_design_system/yomu_design_system.dart';

/// 书架多选态紧凑信息行：常态不占高度，进入管理模式后展开已选数量与批量动作。
class ShelfSelectionInfoBar extends StatelessWidget {
  const ShelfSelectionInfoBar({
    required this.active,
    required this.selectedCount,
    required this.allSelected,
    required this.motion,
    required this.onSelectAll,
    this.onMergeSelected,
    this.onDeleteSelected,
    super.key,
  });

  final bool active;
  final int selectedCount;
  final bool allSelected;
  final AppMotion motion;
  final VoidCallback onSelectAll;
  final VoidCallback? onMergeSelected;
  final VoidCallback? onDeleteSelected;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final theme = Theme.of(context);
    final content = active
        ? Padding(
            padding: const EdgeInsets.fromLTRB(
              AppSpacing.md,
              AppSpacing.xs,
              AppSpacing.md,
              AppSpacing.xs,
            ),
            child: Row(
              children: <Widget>[
                Expanded(
                  child: Text(
                    l10n.selectedCount(selectedCount),
                    key: const Key('shelf-selection-count'),
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: theme.colorScheme.primary,
                      fontWeight: FontWeight.w600,
                      fontFeatures: AppTypography.tabularFigures,
                    ),
                  ),
                ),
                if (onMergeSelected != null)
                  TextButton.icon(
                    key: const Key('shelf-selection-merge'),
                    style: TextButton.styleFrom(
                      tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                      minimumSize: Size.zero,
                      padding: const EdgeInsets.symmetric(
                        horizontal: AppSpacing.sm,
                        vertical: AppSpacing.xs,
                      ),
                    ),
                    onPressed: onMergeSelected,
                    icon: const Icon(Icons.merge_type, size: AppSizes.iconXs),
                    label: Text(l10n.mergeIntoSeries),
                  ),
                if (onDeleteSelected != null)
                  TextButton.icon(
                    key: const Key('shelf-selection-delete'),
                    style: TextButton.styleFrom(
                      foregroundColor: theme.colorScheme.error,
                      tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                      minimumSize: Size.zero,
                      padding: const EdgeInsets.symmetric(
                        horizontal: AppSpacing.sm,
                        vertical: AppSpacing.xs,
                      ),
                    ),
                    onPressed: onDeleteSelected,
                    icon: const Icon(
                      Icons.delete_outline,
                      size: AppSizes.iconXs,
                    ),
                    label: Text(l10n.deleteFromDevice),
                  ),
                TextButton(
                  key: const Key('shelf-selection-all'),
                  style: TextButton.styleFrom(
                    tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                    minimumSize: Size.zero,
                    padding: const EdgeInsets.symmetric(
                      horizontal: AppSpacing.sm,
                      vertical: AppSpacing.xs,
                    ),
                  ),
                  onPressed: allSelected ? null : onSelectAll,
                  child: Text(l10n.selectAll),
                ),
              ],
            ),
          )
        : const SizedBox.shrink();

    // 墨水屏（motion.enabled == false）下直接瞬切，避免 AnimatedSize(Duration.zero)
    // 在 performLayout 中同步触发 markNeedsLayout 断言。
    if (!motion.enabled) return content;
    return AnimatedSize(
      duration: motion.quick,
      curve: motion.standardCurve,
      alignment: Alignment.topCenter,
      child: content,
    );
  }
}
