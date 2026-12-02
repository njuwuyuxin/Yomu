import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';
import 'package:yomu/l10n/app_localizations.dart';
import 'package:yomu/src/data/action_result.dart';
import 'package:yomu/src/providers/app_info_provider.dart';
import 'package:yomu/src/providers/diagnostics_provider.dart';
import 'package:yomu/src/widgets/action_feedback.dart';
import 'package:yomu/src/widgets/diagnostic_log_tile.dart';
import 'package:yomu_design_system/yomu_design_system.dart';

/// 诊断日志页：查看脱敏运行日志、按等级过滤、导出 .txt 附件分享（如发送邮件）或清理。
class DiagnosticsScreen extends ConsumerWidget {
  const DiagnosticsScreen({super.key});

  static const int _maxPreviewRows = 60;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = AppLocalizations.of(context);
    final state = ref.watch(diagnosticsControllerProvider);
    final controller = ref.read(diagnosticsControllerProvider.notifier);
    final entries = state.visibleEntries;
    final previewEntries = entries.length > _maxPreviewRows
        ? entries.sublist(0, _maxPreviewRows)
        : entries;
    final storageSubtitle = state.storage.isEmpty
        ? l10n.diagnosticsStorageEmpty
        : l10n.diagnosticsStorageSummary(
            state.storage.fileCount,
            state.storage.humanSize,
            state.storage.recentEntryCount,
          );
    final shareSubtitle = state.supportEmail.isEmpty
        ? l10n.diagnosticsShareHint
        : l10n.diagnosticsShareHintWithEmail(state.supportEmail);

    return Scaffold(
      body: GlassPageBackground(
        child: RefreshIndicator(
          edgeOffset:
              MediaQuery.paddingOf(context).top + AppSizes.glassHeaderClearance,
          onRefresh: controller.refresh,
          child: CustomScrollView(
            physics: const AlwaysScrollableScrollPhysics(),
            slivers: <Widget>[
              GlassHeaderSliver(
                header: GlassHeader(
                  bar: GlassSurface(
                    shape: AppShapes.of(context, AppShapes.bar),
                    child: Row(
                      children: <Widget>[
                        IconButton(
                          key: const Key('diagnostics-back'),
                          tooltip: MaterialLocalizations.of(context)
                              .backButtonTooltip,
                          onPressed: () {
                            if (Navigator.of(context).canPop()) {
                              context.pop();
                            }
                          },
                          icon: const Icon(Icons.chevron_left),
                        ),
                        Expanded(
                          child: Text(
                            l10n.diagnosticsTitle,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: AppTypography.of(context).headline,
                          ),
                        ),
                        IconButton(
                          key: const Key('diagnostics-refresh'),
                          tooltip: l10n.retry,
                          onPressed: state.isBusy
                              ? null
                              : () => unawaited(controller.refresh()),
                          icon: const Icon(Icons.refresh),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
              SliverPadding(
                padding: const EdgeInsets.only(
                  top: AppSpacing.sm,
                  bottom: AppSizes.navBarClearance,
                ),
                sliver: SliverList.list(
                  children: <Widget>[
                    AppListGroup(
                      header: l10n.diagnosticsStatusHeader,
                      footer: l10n.diagnosticsPrivacyNote,
                      children: <Widget>[
                        ListTile(
                          key: const Key('diagnostics-storage'),
                          leading: const Icon(Icons.article_outlined),
                          title: Text(l10n.diagnosticsTitle),
                          subtitle: Text(storageSubtitle),
                          trailing: state.isBusy
                              ? const SizedBox(
                                  width: AppSizes.iconXs,
                                  height: AppSizes.iconXs,
                                  child: CircularProgressIndicator(
                                    strokeWidth: AppSpacing.xxs,
                                  ),
                                )
                              : null,
                        ),
                        ListTile(
                          key: const Key('diagnostics-share'),
                          leading: const Icon(Icons.share_outlined),
                          title: Text(l10n.diagnosticsShareTitle),
                          subtitle: Text(shareSubtitle),
                          enabled: !state.isBusy,
                          onTap: state.isBusy
                              ? null
                              : () => unawaited(_share(context, ref, l10n)),
                        ),
                        ListTile(
                          key: const Key('diagnostics-copy'),
                          leading: const Icon(Icons.copy_outlined),
                          title: Text(l10n.diagnosticsCopyTitle),
                          subtitle: Text(l10n.diagnosticsCopyHint),
                          enabled: !state.isBusy,
                          onTap: state.isBusy
                              ? null
                              : () => unawaited(_copy(context, ref, l10n)),
                        ),
                        ListTile(
                          key: const Key('diagnostics-clear'),
                          leading: const Icon(Icons.delete_outline),
                          title: Text(l10n.diagnosticsClearTitle),
                          subtitle: Text(l10n.diagnosticsClearHint),
                          enabled: !state.isBusy && !state.storage.isEmpty,
                          onTap: state.isBusy || state.storage.isEmpty
                              ? null
                              : () => unawaited(_clear(context, ref, l10n)),
                        ),
                      ],
                    ),
                    AppListGroup(
                      header: l10n.diagnosticsPreviewHeader,
                      children: <Widget>[
                        Padding(
                          padding: const EdgeInsets.all(AppSpacing.md),
                          child: GlassSegmentedControl<DiagnosticLogFilter>(
                            key: const Key('diagnostics-filter'),
                            segments: <GlassSegment<DiagnosticLogFilter>>[
                              GlassSegment<DiagnosticLogFilter>(
                                value: DiagnosticLogFilter.all,
                                label: l10n.diagnosticsFilterAll,
                              ),
                              GlassSegment<DiagnosticLogFilter>(
                                value: DiagnosticLogFilter.warningsAndErrors,
                                label: l10n.diagnosticsFilterErrors,
                              ),
                            ],
                            selected: state.filter,
                            onSelected: controller.setFilter,
                          ),
                        ),
                        if (previewEntries.isEmpty)
                          Padding(
                            padding: const EdgeInsets.all(AppSpacing.lg),
                            child: Text(
                              l10n.diagnosticsPreviewEmpty,
                              key: const Key('diagnostics-preview-empty'),
                              textAlign: TextAlign.center,
                              style: AppTypography.of(context).caption.copyWith(
                                color: Theme.of(context)
                                    .colorScheme
                                    .onSurfaceVariant,
                              ),
                            ),
                          )
                        else
                          for (var i = 0; i < previewEntries.length; i++)
                            DiagnosticLogTile(
                              key: Key('diagnostics-log-row-$i'),
                              entry: previewEntries[i],
                            ),
                      ],
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Future<void> _share(
    BuildContext context,
    WidgetRef ref,
    AppLocalizations l10n,
  ) async {
    final messenger = ScaffoldMessenger.maybeOf(context);
    final appInfo = ref.read(appInfoProvider).value;
    final versionLabel = appInfo?.label ?? kFallbackAppVersion;
    final supportEmail = ref.read(diagnosticsControllerProvider).supportEmail;
    final localeTag = Localizations.localeOf(context).toLanguageTag();
    final subject = l10n.diagnosticsShareSubject(versionLabel);
    final body = supportEmail.isEmpty
        ? l10n.diagnosticsShareBody
        : l10n.diagnosticsShareBodyWithEmail(supportEmail);

    final result = await ref
        .read(diagnosticsControllerProvider.notifier)
        .shareLogs(
          localeTag: localeTag,
          shareSubject: subject,
          shareBody: body,
        );
    switch (result) {
      case ActionSuccess<Object?>() || ActionCancelled<Object?>():
        break;
      case ActionFailure<Object?>(:final failure):
        if (context.mounted) {
          showFailureSnackBar(messenger, l10n, failure);
        }
    }
  }

  Future<void> _copy(
    BuildContext context,
    WidgetRef ref,
    AppLocalizations l10n,
  ) async {
    final messenger = ScaffoldMessenger.maybeOf(context);
    final localeTag = Localizations.localeOf(context).toLanguageTag();
    final result = await ref
        .read(diagnosticsControllerProvider.notifier)
        .copyLogs(localeTag: localeTag);
    if (!context.mounted) return;
    switch (result) {
      case ActionSuccess<void>():
        showActionSnackBar(messenger, l10n.diagnosticsCopyDone);
      case ActionCancelled<void>():
        break;
      case ActionFailure<void>(:final failure):
        showFailureSnackBar(messenger, l10n, failure);
    }
  }

  Future<void> _clear(
    BuildContext context,
    WidgetRef ref,
    AppLocalizations l10n,
  ) async {
    final messenger = ScaffoldMessenger.maybeOf(context);
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (BuildContext context) => AlertDialog(
        key: const Key('diagnostics-clear-confirm'),
        title: Text(l10n.diagnosticsClearConfirmTitle),
        content: Text(l10n.diagnosticsClearConfirmBody),
        actions: <Widget>[
          TextButton(
            onPressed: () => Navigator.of(context).pop(false),
            child: Text(l10n.cancel),
          ),
          FilledButton(
            key: const Key('diagnostics-clear-ok'),
            onPressed: () => Navigator.of(context).pop(true),
            child: Text(l10n.clear),
          ),
        ],
      ),
    );
    if (confirmed != true || !context.mounted) return;

    final result = await ref
        .read(diagnosticsControllerProvider.notifier)
        .clearLogs();
    if (!context.mounted) return;
    switch (result) {
      case ActionSuccess<void>():
        showActionSnackBar(messenger, l10n.diagnosticsClearDone);
      case ActionCancelled<void>():
        break;
      case ActionFailure<void>(:final failure):
        showFailureSnackBar(messenger, l10n, failure);
    }
  }
}
