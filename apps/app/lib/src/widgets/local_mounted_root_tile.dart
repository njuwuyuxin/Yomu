import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:yomu/l10n/app_localizations.dart';
import 'package:yomu/src/providers/local_library_center_provider.dart';
import 'package:yomu_platform/yomu_platform.dart';

/// 本地书库管理中心的单个已挂载外部目录行（LMB-09 / ADR 0012）。
class LocalMountedRootTile extends StatelessWidget {
  const LocalMountedRootTile({
    required this.root,
    required this.scanning,
    required this.onRescan,
    required this.onEnsureNomedia,
    required this.onUnmount,
    this.onEdit,
    super.key,
  });

  final MountedRootSummary root;
  final bool scanning;
  final VoidCallback onRescan;
  final VoidCallback onEnsureNomedia;
  final VoidCallback onUnmount;
  final VoidCallback? onEdit;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final kindLabel = switch (root.kind) {
      ExternalRootKind.androidSaf => 'SAF',
      ExternalRootKind.iosBookmark => 'iOS Files',
      ExternalRootKind.localDirectory => l10n.localCenterKindFolder,
      ExternalRootKind.webdav => 'WebDAV',
      ExternalRootKind.smb => 'SMB',
    };
    final nomediaNote = root.hasNomedia ? ' · .nomedia' : '';
    return ListTile(
      key: Key('mounted-root-${root.id}'),
      leading: Icon(switch (root.kind) {
        ExternalRootKind.webdav => Icons.cloud_outlined,
        ExternalRootKind.smb => Icons.dns_outlined,
        _ => Icons.folder_outlined,
      }),
      title: Text(
        root.displayName,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
      ),
      subtitle: Text(
        '${l10n.localCenterRootSubtitle(kindLabel, root.booksCount)}$nomediaNote',
        maxLines: 2,
        overflow: TextOverflow.ellipsis,
      ),
      trailing: Row(
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          if (!root.hasNomedia && root.kind.supportsNomedia)
            IconButton(
              key: Key('root-nomedia-${root.id}'),
              tooltip: l10n.localCenterCreateNomedia,
              icon: const Icon(Icons.hide_image_outlined),
              onPressed: scanning ? null : onEnsureNomedia,
            ),
          if (root.kind.isRemote && onEdit != null)
            IconButton(
              key: Key('root-edit-${root.id}'),
              tooltip: l10n.remoteMountEditTooltip,
              icon: const Icon(Icons.tune_outlined),
              onPressed: scanning ? null : onEdit,
            ),
          IconButton(
            key: Key('root-rescan-${root.id}'),
            tooltip: l10n.localCenterRescanRoot,
            icon: const Icon(Icons.refresh),
            onPressed: scanning ? null : onRescan,
          ),
          IconButton(
            key: Key('root-unmount-${root.id}'),
            tooltip: l10n.localCenterUnmountRoot,
            icon: const Icon(Icons.link_off),
            onPressed: scanning ? null : onUnmount,
          ),
        ],
      ),
    );
  }
}

/// 弹出确认对话框安全卸载外部目录（绝不删除原始外部文件）。
Future<void> confirmUnmountExternalRoot(
  BuildContext context,
  WidgetRef ref,
  MountedRootSummary root,
) async {
  final l10n = AppLocalizations.of(context);
  final confirmed = await showDialog<bool>(
    context: context,
    builder: (BuildContext context) => AlertDialog(
      title: Text(l10n.localCenterUnmountTitle),
      content: Text(l10n.localCenterUnmountBody(root.displayName)),
      actions: <Widget>[
        TextButton(
          onPressed: () => Navigator.of(context).pop(false),
          child: Text(l10n.cancel),
        ),
        FilledButton(
          key: const Key('confirm-unmount-root'),
          onPressed: () => Navigator.of(context).pop(true),
          child: Text(l10n.localCenterUnmountRoot),
        ),
      ],
    ),
  );
  if (confirmed == true) {
    await ref.read(localLibraryScanProvider.notifier).unmountRoot(root);
  }
}
