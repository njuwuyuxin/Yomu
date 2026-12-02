import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:yomu/l10n/app_localizations.dart';
import 'package:yomu/src/providers/local_storage_provider.dart';
import 'package:yomu_design_system/yomu_design_system.dart';

/// 本地书库管理中心的「存储空间」分组：
/// 将受管机内书、外部原位挂载书、封面缩略图缓存与索引数据库拆开展示，并提供清理/整理入口。
class LocalStorageSection extends ConsumerStatefulWidget {
  const LocalStorageSection({super.key});

  @override
  ConsumerState<LocalStorageSection> createState() =>
      _LocalStorageSectionState();
}

class _LocalStorageSectionState extends ConsumerState<LocalStorageSection> {
  bool _clearingCovers = false;
  bool _compactingDb = false;

  Future<void> _confirmClearCovers() async {
    final l10n = AppLocalizations.of(context);
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (BuildContext context) {
        return AlertDialog(
          title: Text(l10n.storageClearCoversConfirmTitle),
          content: Text(l10n.storageClearCoversConfirmBody),
          actions: <Widget>[
            TextButton(
              onPressed: () => Navigator.of(context).pop(false),
              child: Text(l10n.cancel),
            ),
            FilledButton(
              onPressed: () => Navigator.of(context).pop(true),
              child: Text(l10n.clear),
            ),
          ],
        );
      },
    );
    if (!(confirmed ?? false) || !mounted) return;

    setState(() => _clearingCovers = true);
    try {
      final result = await clearLocalCoverThumbnails(ref);
      if (!mounted) return;
      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(
          SnackBar(
            content: Text(
              l10n.storageClearCoversDone(
                result.removedFiles,
                formatStorageBytes(result.reclaimedBytes),
              ),
            ),
          ),
        );
    } finally {
      if (mounted) setState(() => _clearingCovers = false);
    }
  }

  Future<void> _runCompactDatabase() async {
    final l10n = AppLocalizations.of(context);
    setState(() => _compactingDb = true);
    try {
      final result = await compactLocalDatabases(ref);
      if (!mounted) return;
      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(
          SnackBar(
            content: Text(
              l10n.storageCompactDone(
                formatStorageBytes(result.reclaimedBytes),
              ),
            ),
          ),
        );
    } finally {
      if (mounted) setState(() => _compactingDb = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final breakdown = ref.watch(localStorageBreakdownProvider).value;

    final managedSubtitle = breakdown == null
        ? '—'
        : l10n.storageManagedBooksSummary(
            breakdown.managedBooksCount,
            formatStorageBytes(breakdown.managedBooksBytes),
          );
    final externalSubtitle = breakdown == null
        ? '—'
        : l10n.storageExternalBooksSummary(
            breakdown.externalBooksCount,
            formatStorageBytes(breakdown.externalBooksBytes),
          );
    final coverSubtitle = breakdown == null
        ? '—'
        : (breakdown.coverThumbsCount == 0
              ? l10n.storageCoverThumbsEmpty
              : l10n.storageCoverThumbsSummary(
                  breakdown.coverThumbsCount,
                  formatStorageBytes(breakdown.coverThumbsBytes),
                ));
    final dbSubtitle = breakdown == null
        ? '—'
        : l10n.storageIndexDbSummary(
            formatStorageBytes(breakdown.databaseBytes),
          );

    return AppListGroup(
      header: l10n.storage,
      children: <Widget>[
        ListTile(
          key: const Key('local-center-storage-managed'),
          leading: const Icon(Icons.sd_storage_outlined),
          title: Text(l10n.storageManagedBooksTitle),
          subtitle: Text(managedSubtitle),
        ),
        if (breakdown != null && breakdown.externalBooksCount > 0)
          ListTile(
            key: const Key('local-center-storage-external'),
            leading: const Icon(Icons.drive_folder_upload_outlined),
            title: Text(l10n.storageExternalBooksTitle),
            subtitle: Text(externalSubtitle),
          ),
        ListTile(
          key: const Key('local-center-storage-covers'),
          leading: const Icon(Icons.photo_library_outlined),
          title: Text(l10n.storageCoverThumbsTitle),
          subtitle: Text(coverSubtitle),
          trailing: TextButton(
            key: const Key('local-center-clear-covers'),
            onPressed:
                _clearingCovers ||
                    breakdown == null ||
                    breakdown.coverThumbsCount == 0
                ? null
                : () => unawaited(_confirmClearCovers()),
            child: Text(l10n.clear),
          ),
        ),
        ListTile(
          key: const Key('local-center-storage-db'),
          leading: const Icon(Icons.storage_outlined),
          title: Text(l10n.storageIndexDbTitle),
          subtitle: Text(dbSubtitle),
          trailing: TextButton(
            key: const Key('local-center-compact-db'),
            onPressed: _compactingDb || breakdown == null
                ? null
                : () => unawaited(_runCompactDatabase()),
            child: Text(l10n.storageCompactAction),
          ),
        ),
      ],
    );
  }
}
