import 'dart:async';

import 'package:yomu_design_system/src/components/glass_surface.dart';
import 'package:yomu_design_system/src/components/pressable_scale.dart';
import 'package:yomu_design_system/src/haptics.dart';
import 'package:yomu_design_system/src/materials.dart';
import 'package:yomu_design_system/src/shapes.dart';
import 'package:yomu_design_system/src/themes.dart';
import 'package:yomu_design_system/src/tokens.dart';
import 'package:yomu_design_system/src/typography.dart';
import 'package:material_ui/material_ui.dart';

/// 玻璃胶囊主按钮（"继续阅读"、开始阅读、重试、连接）。
///
/// 为什么不直接用 `FilledButton`：页面上其他浮层都是液态玻璃，
/// 一块实心主色塑料会显得突兀。这里和导航条同一材质——玻璃底 + 主色文字；
/// 墨水屏没有彩色可表达层级，反白成墨底纸字（token 退化，调用方不判断）。
class GlassPillButton extends StatelessWidget {
  const GlassPillButton({
    required this.label,
    required this.onPressed,
    this.icon,
    this.expanded = false,
    this.busy = false,
    this.compact = false,
    this.materialKind = AppMaterialKind.bar,
    this.foregroundColor,
    this.borderSide,
    super.key,
  });

  final String label;
  final VoidCallback? onPressed;

  /// 可选前置图标（播放 / 刷新 / 连接）。
  final IconData? icon;

  /// true = 撑满可用宽度（表单里的主按钮）。
  final bool expanded;

  /// true = 显示转圈并屏蔽点击（提交中）。
  final bool busy;

  /// true = 紧凑轻浮微胶囊尺寸（压在内容画面上时减少遮挡）。
  final bool compact;

  /// 玻璃材质档位；默认 [AppMaterialKind.bar]（液态玻璃），
  /// 压在高反差漫画画面上的浮层可切 [AppMaterialKind.chrome] 避免边缘色散。
  final AppMaterialKind materialKind;

  /// 可选自定义前景（文字与图标）颜色。
  final Color? foregroundColor;

  /// 可选外轮廓细描边（如深色磨砂胶囊压在纯黑背景上时托出边界）。
  final BorderSide? borderSide;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final eink = AppTheme.isEink(theme);
    final baseShape = AppShapes.of(context, AppShapes.bar);
    final shape = borderSide != null && baseShape is OutlinedBorder
        ? baseShape.copyWith(side: borderSide)
        : baseShape;
    final useEinkInvertedFill = eink && materialKind == AppMaterialKind.bar;
    final foreground =
        foregroundColor ??
        (useEinkInvertedFill ? AppTheme.einkPaper : theme.colorScheme.primary);
    final fill = useEinkInvertedFill ? AppTheme.einkInk : null;
    final height = compact ? AppSizes.compactPillHeight : AppSizes.minTouch;
    final horizontalPadding = compact
        ? AppSpacing.sm + AppSpacing.xs
        : AppSpacing.lg;
    final iconSize = compact ? AppSizes.iconXs : AppSizes.iconMd;
    final iconGap = compact ? AppSpacing.xs : AppSpacing.sm;
    final typography = AppTypography.of(context);
    final labelStyle = compact
        ? typography.label.copyWith(color: foreground)
        : typography.label.copyWith(
            color: foreground,
            fontSize: typography.body.fontSize,
          );

    void handleTap() {
      if (busy) return;
      final onPressed = this.onPressed;
      if (onPressed == null) return;
      unawaited(AppHaptics.selection());
      onPressed();
    }

    final child = SizedBox(
      height: height,
      child: DecoratedBox(
        decoration: ShapeDecoration(
          shape: shape,
          color: fill ?? Colors.transparent,
        ),
        child: Padding(
          padding: EdgeInsets.symmetric(horizontal: horizontalPadding),
          child: Row(
            mainAxisSize: expanded ? MainAxisSize.max : MainAxisSize.min,
            mainAxisAlignment: MainAxisAlignment.center,
            children: <Widget>[
              if (busy)
                SizedBox(
                  width: AppSizes.iconSm,
                  height: AppSizes.iconSm,
                  child: CircularProgressIndicator(
                    strokeWidth: 2,
                    color: foreground,
                  ),
                )
              else ...<Widget>[
                if (icon != null) ...<Widget>[
                  Icon(icon, size: iconSize, color: foreground),
                  SizedBox(width: iconGap),
                ],
                Flexible(
                  child: Text(
                    label,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: labelStyle,
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
    );

    final button = Semantics(
      container: true,
      button: true,
      enabled: onPressed != null && !busy,
      label: label,
      onTap: onPressed == null || busy ? null : handleTap,
      child: ExcludeSemantics(
        child: PressableScale(
          enabled: onPressed != null && !busy,
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: onPressed == null || busy ? null : handleTap,
            child: GlassSurface(
              shape: baseShape,
              kind: materialKind,
              shadows: AppShadows.card,
              child: child,
            ),
          ),
        ),
      ),
    );

    return expanded ? SizedBox(width: double.infinity, child: button) : button;
  }
}
