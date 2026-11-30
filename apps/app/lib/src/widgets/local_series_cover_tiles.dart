import 'dart:typed_data';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:yomu/l10n/app_localizations.dart';
import 'package:yomu/src/providers/library_providers.dart';
import 'package:yomu/src/widgets/cover_image.dart';
import 'package:yomu_design_system/yomu_design_system.dart';
import 'package:yomu_domain/yomu_domain.dart';

/// 本地系列封面设置面板顶部的「上传本地图片」入口卡片。
class SeriesUploadCoverCard extends ConsumerWidget {
  const SeriesUploadCoverCard({
    required this.seriesId,
    required this.hasCustomCover,
    required this.uploading,
    required this.disabled,
    required this.onTap,
    super.key,
  });

  final String seriesId;
  final bool hasCustomCover;
  final bool uploading;
  final bool disabled;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = AppLocalizations.of(context);
    final theme = Theme.of(context);
    final eink = AppTheme.isEink(theme);
    final cardShape = AppShapes.of(context, AppShapes.card);
    final coverShape = AppShapes.of(context, AppShapes.cover);
    final cover = hasCustomCover
        ? ref.watch(
            seriesCoverProvider((sourceKey: kLocalSourceKey, id: seriesId)),
          )
        : null;
    final previewBytes = switch (cover) {
      AsyncData<Uint8List?>(:final value) => value,
      _ => null,
    };

    return Material(
      color: eink ? AppTheme.einkPaper : theme.colorScheme.surfaceContainerLow,
      shape: RoundedRectangleBorder(
        borderRadius: cardShape is RoundedRectangleBorder
            ? cardShape.borderRadius
            : BorderRadius.circular(AppRadii.md),
        side: BorderSide(
          color: hasCustomCover
              ? (eink ? AppTheme.einkInk : theme.colorScheme.primary)
              : theme.colorScheme.outlineVariant,
          width: hasCustomCover ? AppSpacing.xxs : AppSizes.hairline,
        ),
      ),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        key: const Key('series-cover-upload-button'),
        onTap: disabled ? null : onTap,
        child: Padding(
          padding: const EdgeInsets.symmetric(
            horizontal: AppSpacing.md,
            vertical: AppSpacing.sm,
          ),
          child: Row(
            children: <Widget>[
              ClipPath(
                clipper: ShapeBorderClipper(shape: coverShape),
                child: SizedBox.fromSize(
                  size: AppSizes.rowCover,
                  child: previewBytes != null && previewBytes.isNotEmpty
                      ? CoverImage(bytes: previewBytes)
                      : DecoratedBox(
                          decoration: BoxDecoration(
                            color: eink
                                ? AppTheme.einkInk.withValues(alpha: 0.08)
                                : theme.colorScheme.primaryContainer,
                          ),
                          child: Icon(
                            Icons.add_photo_alternate_outlined,
                            size: AppSizes.iconLg,
                            color: eink
                                ? AppTheme.einkInk
                                : theme.colorScheme.onPrimaryContainer,
                          ),
                        ),
                ),
              ),
              const SizedBox(width: AppSpacing.md),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: <Widget>[
                    Text(
                      l10n.uploadCustomCover,
                      style: theme.textTheme.titleSmall?.copyWith(
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    const SizedBox(height: AppSpacing.xxs),
                    Text(
                      hasCustomCover
                          ? l10n.usingCustomCoverHint
                          : l10n.uploadCustomCoverHint,
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: theme.colorScheme.onSurfaceVariant,
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: AppSpacing.sm),
              if (uploading)
                const SizedBox.square(
                  dimension: AppSizes.iconMd,
                  child: CircularProgressIndicator(strokeWidth: AppSpacing.xxs),
                )
              else ...<Widget>[
                if (hasCustomCover) ...<Widget>[
                  const SelectionBadge(
                    key: Key('series-cover-custom-active'),
                    selected: true,
                  ),
                  const SizedBox(width: AppSpacing.xs),
                ],
                Icon(
                  Icons.chevron_right,
                  color: theme.colorScheme.onSurfaceVariant,
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}

/// 封面选择网格里的单本单行本封面卡片。
class SeriesVolumeCoverTile extends ConsumerWidget {
  const SeriesVolumeCoverTile({
    required this.book,
    required this.selected,
    required this.disabled,
    required this.onTap,
    super.key,
  });

  final Book book;
  final bool selected;
  final bool disabled;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = Theme.of(context);
    final eink = AppTheme.isEink(theme);
    final coverShape = AppShapes.of(context, AppShapes.cover);
    final cover = ref.watch(
      bookCoverProvider((sourceKey: kLocalSourceKey, id: book.id)),
    );
    final bytes = switch (cover) {
      AsyncData<Uint8List?>(:final value) => value,
      _ => null,
    };
    final label = book.number.isEmpty
        ? book.name
        : '#${book.number} · ${book.name}';

    return Semantics(
      button: true,
      selected: selected,
      label: label,
      child: PressableScale(
        child: InkWell(
          key: Key('series-cover-book-${book.id}'),
          customBorder: coverShape,
          onTap: disabled ? null : onTap,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: <Widget>[
              Expanded(
                child: DecoratedBox(
                  decoration: ShapeDecoration(
                    shape: coverShape,
                    shadows: selected
                        ? AppShadows.selectedCover(
                            context,
                            color: theme.colorScheme.primary,
                          )
                        : AppShadows.of(context, AppShadows.cover),
                  ),
                  child: ClipPath(
                    clipper: ShapeBorderClipper(shape: coverShape),
                    child: Stack(
                      fit: StackFit.expand,
                      children: <Widget>[
                        if (bytes == null || bytes.isEmpty)
                          DecoratedBox(
                            decoration: BoxDecoration(
                              color: theme.colorScheme.surfaceContainerHighest,
                            ),
                            child: Icon(
                              Icons.menu_book_outlined,
                              size: AppSizes.iconLg,
                              color: theme.colorScheme.onSurfaceVariant,
                            ),
                          )
                        else
                          CoverImage(bytes: bytes),
                        if (eink || selected)
                          IgnorePointer(
                            child: DecoratedBox(
                              decoration: ShapeDecoration(
                                shape: RoundedRectangleBorder(
                                  borderRadius:
                                      coverShape is RoundedRectangleBorder
                                      ? coverShape.borderRadius
                                      : BorderRadius.circular(
                                          eink ? 0 : AppRadii.xs,
                                        ),
                                  side: BorderSide(
                                    color: selected
                                        ? (eink
                                              ? AppTheme.einkInk
                                              : theme.colorScheme.primary)
                                        : theme.colorScheme.outlineVariant,
                                    width: selected
                                        ? AppSpacing.xxs
                                        : AppSizes.hairline,
                                  ),
                                ),
                              ),
                            ),
                          ),
                        if (selected)
                          Positioned(
                            top: AppSpacing.xs,
                            right: AppSpacing.xs,
                            child: SelectionBadge(
                              key: Key('series-cover-selected-${book.id}'),
                              selected: true,
                            ),
                          ),
                      ],
                    ),
                  ),
                ),
              ),
              const SizedBox(height: AppSpacing.xs),
              Text(
                label,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: theme.textTheme.labelMedium?.copyWith(
                  fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
                  color: selected
                      ? (eink ? AppTheme.einkInk : theme.colorScheme.primary)
                      : null,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
