import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:yomu/l10n/app_localizations.dart';
import 'package:yomu/src/providers/app_info_provider.dart';
import 'package:yomu/src/providers/app_update_provider.dart';
import 'package:yomu/src/widgets/app_update_dialog.dart';
import 'package:yomu_design_system/yomu_design_system.dart';
import 'package:yomu_domain/yomu_domain.dart';

/// 设置页的「关于」分组（含版本号、开源许可，以及 GitHub 分发版专属的自更新控件）。
///
/// 当 `selfUpdateEnabledProvider` 为 `false`（Google Play 分发构建）时，
/// 仅显示版本号与开源许可，不呈现任何检查更新或通道切换入口。
class SettingsAboutSection extends ConsumerWidget {
  const SettingsAboutSection({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = AppLocalizations.of(context);
    final appInfo = ref.watch(appInfoProvider).value;
    final selfUpdateEnabled = ref.watch(selfUpdateEnabledProvider);

    return AppListGroup(
      header: l10n.about,
      children: <Widget>[
        ListTile(
          key: const Key('settings-version'),
          title: Text(l10n.version),
          // 真的版本号来自构建产物（ADR 0007）；还没读到/读不到时
          // 立刻回退到 pubspec 版本常量，不留一个 "—" 的空窗。
          trailing: Text(appInfo?.label ?? kFallbackAppVersion),
        ),
        if (selfUpdateEnabled) ..._buildUpdateTiles(context, ref, l10n),
        ListTile(
          key: const Key('settings-licenses'),
          leading: const Icon(Icons.description_outlined),
          title: Text(l10n.openSourceLicenses),
          onTap: () => showLicensePage(
            context: context,
            applicationName: 'Yomu',
            applicationVersion: appInfo?.version ?? kFallbackAppVersion,
          ),
        ),
      ],
    );
  }

  List<Widget> _buildUpdateTiles(
    BuildContext context,
    WidgetRef ref,
    AppLocalizations l10n,
  ) {
    final update = ref.watch(appUpdateProvider);
    final controller = ref.read(appUpdateProvider.notifier);
    final theme = Theme.of(context);

    final subtitleText = switch (update.phase) {
      AppUpdatePhase.checking => l10n.updateChecking,
      AppUpdatePhase.upToDate => l10n.updateUpToDate,
      AppUpdatePhase.available ||
      AppUpdatePhase.downloading ||
      AppUpdatePhase.verifying ||
      AppUpdatePhase.readyToInstall ||
      AppUpdatePhase.permissionRequired when update.availableRelease != null =>
        l10n.updateAvailableBadge(update.availableRelease!.version),
      AppUpdatePhase.error when update.failure != null => updateFailureText(
        l10n,
        update.failure!,
      ),
      _ => null,
    };

    return <Widget>[
      ListTile(
        key: const Key('settings-check-updates'),
        leading: const Icon(Icons.system_update_alt_outlined),
        title: Text(l10n.updateCheck),
        subtitle: subtitleText == null ? null : Text(subtitleText),
        trailing: update.phase == AppUpdatePhase.checking
            ? const SizedBox(
                width: AppSizes.iconXs,
                height: AppSizes.iconXs,
                child: CircularProgressIndicator(strokeWidth: AppSpacing.xxs),
              )
            : (update.availableRelease != null
                  ? Icon(
                      Icons.new_releases_outlined,
                      color: theme.colorScheme.primary,
                    )
                  : const Icon(Icons.chevron_right)),
        onTap: update.phase == AppUpdatePhase.checking
            ? null
            : () => unawaited(_handleCheckTap(context, ref, l10n)),
      ),
      SwitchListTile(
        key: const Key('settings-auto-check-updates'),
        value: update.autoCheckEnabled,
        onChanged: controller.setAutoCheckEnabled,
        title: Text(l10n.updateAutoCheck),
        subtitle: Text(l10n.updateAutoCheckHint),
      ),
      ListTile(
        key: const Key('settings-update-channel'),
        title: Text(l10n.updateChannel),
        subtitle: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            if (update.channel == UpdateChannel.prerelease) ...<Widget>[
              const SizedBox(height: AppSpacing.xxs),
              Text(l10n.updateChannelPrereleaseHint),
            ],
            const SizedBox(height: AppSpacing.sm),
            GlassSegmentedControl<UpdateChannel>(
              segments: <GlassSegment<UpdateChannel>>[
                GlassSegment<UpdateChannel>(
                  value: UpdateChannel.stable,
                  label: l10n.updateChannelStable,
                ),
                GlassSegment<UpdateChannel>(
                  value: UpdateChannel.prerelease,
                  label: l10n.updateChannelPrerelease,
                ),
              ],
              selected: update.channel,
              onSelected: controller.setChannel,
            ),
          ],
        ),
      ),
    ];
  }

  Future<void> _handleCheckTap(
    BuildContext context,
    WidgetRef ref,
    AppLocalizations l10n,
  ) async {
    final current = ref.read(appUpdateProvider);
    if (current.availableRelease != null) {
      ref.read(appUpdateProvider.notifier).consumeDialogPrompt();
      await showAppUpdateDialog(context);
      return;
    }

    await ref.read(appUpdateProvider.notifier).checkForUpdates(manual: true);
    if (!context.mounted) return;
    final next = ref.read(appUpdateProvider);
    if (next.availableRelease != null) {
      ref.read(appUpdateProvider.notifier).consumeDialogPrompt();
      await showAppUpdateDialog(context);
      return;
    }
    if (next.phase == AppUpdatePhase.upToDate) {
      _toast(context, l10n.updateUpToDate);
    } else if (next.phase == AppUpdatePhase.error && next.failure != null) {
      _toast(context, updateFailureText(l10n, next.failure!));
    }
  }

  void _toast(BuildContext context, String message) {
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(message)));
  }
}
