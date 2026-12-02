import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:yomu/l10n/app_localizations.dart';
import 'package:yomu/src/data/action_result.dart';
import 'package:yomu/src/data/prefs_backup.dart';
import 'package:yomu/src/providers/settings_backup_controller.dart';
import 'package:yomu/src/widgets/action_feedback.dart';
import 'package:yomu_design_system/yomu_design_system.dart';

/// 设置页的"备份"分组（SET-02）：导出到剪贴板 / 从剪贴板导入。
///
/// 编排、剪贴板交互、异常语义翻译与原子回滚全部交由 [SettingsBackupController] 承担，
/// 本 Widget 只负责二次确认弹窗与结果提示。
class SettingsBackupSection extends ConsumerWidget {
  const SettingsBackupSection({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = AppLocalizations.of(context);
    return AppListGroup(
      header: l10n.settingsBackup,
      children: <Widget>[
        ListTile(
          key: const Key('settings-export-prefs'),
          leading: const Icon(Icons.upload_outlined),
          title: Text(l10n.settingsExportPrefs),
          subtitle: Text(l10n.settingsExportPrefsHint),
          onTap: () => unawaited(_export(context, ref, l10n)),
        ),
        ListTile(
          key: const Key('settings-import-prefs'),
          leading: const Icon(Icons.download_outlined),
          title: Text(l10n.settingsImportPrefs),
          subtitle: Text(l10n.settingsImportPrefsHint),
          onTap: () => unawaited(_import(context, ref, l10n)),
        ),
      ],
    );
  }

  Future<void> _export(
    BuildContext context,
    WidgetRef ref,
    AppLocalizations l10n,
  ) async {
    final messenger = ScaffoldMessenger.maybeOf(context);
    final result = await ref
        .read(settingsBackupControllerProvider)
        .exportToClipboard();
    if (!context.mounted) return;
    switch (result) {
      case ActionSuccess<void>():
        showActionSnackBar(messenger, l10n.settingsExportDone);
      case ActionCancelled<void>():
        break;
      case ActionFailure<void>(:final failure):
        showFailureSnackBar(messenger, l10n, failure);
    }
  }

  Future<void> _import(
    BuildContext context,
    WidgetRef ref,
    AppLocalizations l10n,
  ) async {
    final messenger = ScaffoldMessenger.maybeOf(context);
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (BuildContext context) => AlertDialog(
        key: const Key('settings-import-confirm'),
        title: Text(l10n.settingsImportPrefs),
        content: Text(l10n.settingsImportPrefsBody),
        actions: <Widget>[
          TextButton(
            onPressed: () => Navigator.of(context).pop(false),
            child: Text(l10n.cancel),
          ),
          TextButton(
            key: const Key('settings-import-ok'),
            onPressed: () => Navigator.of(context).pop(true),
            child: Text(l10n.settingsImportConfirm),
          ),
        ],
      ),
    );
    if (confirmed != true || !context.mounted) return;

    final result = await ref
        .read(settingsBackupControllerProvider)
        .importFromClipboard();
    if (!context.mounted) return;
    switch (result) {
      case SettingsImportSuccess():
        showActionSnackBar(messenger, l10n.settingsImportDone);
      case SettingsImportEmptyClipboard():
        showActionSnackBar(messenger, l10n.settingsImportEmpty);
      case SettingsImportInvalidBackup(:final error):
        showActionSnackBar(messenger, _backupErrorText(l10n, error));
      case SettingsImportFailed(:final failure):
        showFailureSnackBar(messenger, l10n, failure);
    }
  }

  String _backupErrorText(AppLocalizations l10n, PrefsBackupException error) =>
      switch (error.kind) {
        PrefsBackupErrorKind.invalidJson => l10n.backupErrorInvalidJson,
        PrefsBackupErrorKind.invalidFormat => l10n.backupErrorInvalidFormat,
        PrefsBackupErrorKind.unsupportedVersion =>
          l10n.backupErrorUnsupportedVersion(error.version ?? 0),
        PrefsBackupErrorKind.invalidPrefs => l10n.backupErrorInvalidPrefs,
      };
}
