import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:yomu/l10n/app_localizations.dart';
import 'package:yomu/src/data/update/app_update_failure.dart';
import 'package:yomu/src/providers/app_update_provider.dart';
import 'package:yomu_design_system/yomu_design_system.dart';

enum _AppUpdateDialogResult { snoozed }

/// 展示新版更新日志、下载进度、SHA-256 校验与安装引导的弹窗。
///
/// [showSnoozeOption] 为 `true`（每日冷启动自动检查）时提供「七天内不提示新版本」选项，
/// 点击后写入 7 天静默期并弹出说明小窗提示用户仍可在设置页手动检查更新。
Future<void> showAppUpdateDialog(
  BuildContext context, {
  bool showSnoozeOption = true,
}) async {
  final result = await showDialog<_AppUpdateDialogResult>(
    context: context,
    barrierDismissible: true,
    builder: (BuildContext context) =>
        AppUpdateDialog(showSnoozeOption: showSnoozeOption),
  );
  if (result == _AppUpdateDialogResult.snoozed && context.mounted) {
    await showUpdateSnoozedNoticeDialog(context);
  }
}

/// 点击「七天内不提示新版本」后弹出的轻量说明小窗。
Future<void> showUpdateSnoozedNoticeDialog(BuildContext context) =>
    showDialog<void>(
      context: context,
      barrierDismissible: true,
      builder: (BuildContext context) => const UpdateSnoozedNoticeDialog(),
    );

class UpdateSnoozedNoticeDialog extends StatelessWidget {
  const UpdateSnoozedNoticeDialog({super.key});

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    return AlertDialog(
      key: const Key('update-snoozed-notice-dialog'),
      title: Text(l10n.updateSnoozedNoticeTitle),
      content: Text(l10n.updateSnoozedNoticeBody),
      actions: <Widget>[
        FilledButton(
          key: const Key('update-snoozed-notice-confirm'),
          onPressed: () => Navigator.of(context).pop(),
          child: Text(l10n.updateSnoozedNoticeConfirm),
        ),
      ],
    );
  }
}

class AppUpdateDialog extends ConsumerWidget {
  const AppUpdateDialog({this.showSnoozeOption = true, super.key});

  final bool showSnoozeOption;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = AppLocalizations.of(context);
    final state = ref.watch(appUpdateProvider);
    final controller = ref.read(appUpdateProvider.notifier);
    final release = state.availableRelease;
    final asset = state.selectedAsset;
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;

    if (release == null) {
      return AlertDialog(
        key: const Key('update-dialog'),
        title: Text(l10n.updateDialogTitle),
        content: Text(l10n.updateUpToDate),
        actions: <Widget>[
          TextButton(
            onPressed: () => Navigator.of(context).pop(),
            child: Text(l10n.done),
          ),
        ],
      );
    }

    final isDownloading = state.phase == AppUpdatePhase.downloading;
    final isVerifying = state.phase == AppUpdatePhase.verifying;
    final isBusy = isDownloading || isVerifying;
    final canInAppInstall = state.canInstallInApp && asset != null;

    return AlertDialog(
      key: const Key('update-dialog'),
      title: Row(
        children: <Widget>[
          Expanded(child: Text(l10n.updateDialogTitle)),
          if (release.isPrerelease)
            Container(
              padding: const EdgeInsets.symmetric(
                horizontal: AppSpacing.sm,
                vertical: AppSpacing.xxs,
              ),
              decoration: BoxDecoration(
                color: colorScheme.secondaryContainer,
                borderRadius: BorderRadius.circular(AppRadii.sm),
              ),
              child: Text(
                l10n.updatePrereleaseTag,
                style: theme.textTheme.labelSmall?.copyWith(
                  color: colorScheme.onSecondaryContainer,
                ),
              ),
            ),
        ],
      ),
      content: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: AppSizes.formMaxWidth),
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              Text(
                l10n.updateVersionLabel(release.version),
                style: theme.textTheme.titleSmall,
              ),
              if (asset != null) ...<Widget>[
                const SizedBox(height: AppSpacing.xs),
                Text(
                  l10n.updatePackageMeta(
                    asset.abi,
                    _formatBytes(asset.sizeBytes),
                  ),
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: colorScheme.onSurfaceVariant,
                  ),
                ),
              ],
              const SizedBox(height: AppSpacing.md),
              Container(
                width: double.infinity,
                padding: const EdgeInsets.all(AppSpacing.md),
                decoration: BoxDecoration(
                  color: colorScheme.surfaceContainerHighest,
                  borderRadius: BorderRadius.circular(AppRadii.md),
                ),
                child: Text(
                  release.notes.isEmpty
                      ? l10n.updateNoReleaseNotes
                      : release.notes,
                  style: theme.textTheme.bodyMedium,
                ),
              ),
              if (isDownloading) ...<Widget>[
                const SizedBox(height: AppSpacing.md),
                LinearProgressIndicator(
                  value: state.downloadProgress,
                  minHeight: AppSizes.progressBar,
                ),
                const SizedBox(height: AppSpacing.xs),
                Text(
                  l10n.updateDownloading(
                    _formatProgress(state.receivedBytes, state.totalBytes),
                  ),
                  style: theme.textTheme.bodySmall,
                ),
              ],
              if (isVerifying) ...<Widget>[
                const SizedBox(height: AppSpacing.md),
                const LinearProgressIndicator(minHeight: AppSizes.progressBar),
                const SizedBox(height: AppSpacing.xs),
                Text(l10n.updateVerifying, style: theme.textTheme.bodySmall),
              ],
              if (state.phase == AppUpdatePhase.permissionRequired) ...<Widget>[
                const SizedBox(height: AppSpacing.md),
                Text(
                  l10n.updatePermissionHint,
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: colorScheme.primary,
                  ),
                ),
              ],
              if (state.phase == AppUpdatePhase.readyToInstall) ...<Widget>[
                const SizedBox(height: AppSpacing.md),
                Text(
                  l10n.updateReadyHint,
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: colorScheme.primary,
                  ),
                ),
              ],
              if (state.phase == AppUpdatePhase.error &&
                  state.failure != null) ...<Widget>[
                const SizedBox(height: AppSpacing.md),
                Text(
                  updateFailureText(l10n, state.failure!),
                  key: const Key('update-dialog-error'),
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: colorScheme.error,
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
      actions: <Widget>[
        if (isBusy)
          TextButton(
            key: const Key('update-cancel-download'),
            onPressed: controller.cancelDownload,
            child: Text(l10n.cancel),
          )
        else ...<Widget>[
          if (showSnoozeOption)
            TextButton(
              key: const Key('update-snooze-7d'),
              onPressed: () {
                unawaited(controller.snoozeAutoCheckPrompt());
                Navigator.of(context).pop(_AppUpdateDialogResult.snoozed);
              },
              child: Text(l10n.updateSnoozeSevenDays),
            ),
          TextButton(
            key: const Key('update-skip-version'),
            onPressed: () {
              unawaited(controller.skipCurrentRelease());
              Navigator.of(context).pop();
            },
            child: Text(l10n.updateSkipVersion),
          ),
          TextButton(
            key: const Key('update-open-browser'),
            onPressed: () => unawaited(controller.openReleasePage()),
            child: Text(l10n.updateOpenInBrowser),
          ),
          if (canInAppInstall)
            FilledButton(
              key: const Key('update-install-action'),
              onPressed: () => unawaited(controller.downloadAndInstall()),
              child: Text(
                state.phase == AppUpdatePhase.permissionRequired ||
                        state.phase == AppUpdatePhase.readyToInstall
                    ? l10n.updateContinueInstall
                    : l10n.updateDownloadAndInstall,
              ),
            )
          else
            FilledButton(
              key: const Key('update-later-action'),
              onPressed: () => Navigator.of(context).pop(),
              child: Text(l10n.updateLater),
            ),
        ],
      ],
    );
  }
}

/// 将自更新密封错误枚举映射为面向用户的本地化文案。
String updateFailureText(AppLocalizations l10n, AppUpdateFailure failure) =>
    switch (failure.kind) {
      AppUpdateFailureKind.network => l10n.updateErrorNetwork,
      AppUpdateFailureKind.rateLimited => l10n.updateErrorRateLimited,
      AppUpdateFailureKind.parseFailed => l10n.updateErrorParse,
      AppUpdateFailureKind.noCompatibleAsset => l10n.updateErrorNoAsset,
      AppUpdateFailureKind.checksumMismatch => l10n.updateErrorChecksum,
      AppUpdateFailureKind.permissionRequired => l10n.updatePermissionHint,
      AppUpdateFailureKind.installFailed => l10n.updateErrorInstall,
      AppUpdateFailureKind.unsupported => l10n.updateErrorUnsupported,
      AppUpdateFailureKind.cancelled => l10n.cancel,
    };

String _formatBytes(int? bytes) {
  if (bytes == null || bytes <= 0) return '—';
  const kb = 1024;
  const mb = 1024 * 1024;
  if (bytes >= mb) return '${(bytes / mb).toStringAsFixed(1)} MB';
  if (bytes >= kb) return '${(bytes / kb).toStringAsFixed(0)} KB';
  return '$bytes B';
}

String _formatProgress(int received, int total) {
  if (total > 0) {
    final pct = ((received / total) * 100).clamp(0, 100).toStringAsFixed(0);
    return '$pct% (${_formatBytes(received)} / ${_formatBytes(total)})';
  }
  return _formatBytes(received);
}
