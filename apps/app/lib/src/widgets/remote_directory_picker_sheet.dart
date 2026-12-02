import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:yomu/l10n/app_localizations.dart';
import 'package:yomu/src/providers/remote_mount_browser_provider.dart';
import 'package:yomu_design_system/yomu_design_system.dart';
import 'package:yomu_platform/yomu_platform.dart';

typedef RemoteDirectoryLoader = Future<List<RemoteDirectoryEntryView>> Function(
  String path,
);

/// 协议无关的远程目录选择器（供 WebDAV 与 SMB 挂载流程共用）。
Future<String?> showRemoteDirectoryPickerSheet(
  BuildContext context, {
  required String initialPath,
  required RemoteDirectoryLoader loader,
}) {
  return showModalBottomSheet<String>(
    context: context,
    useRootNavigator: true,
    isScrollControlled: true,
    showDragHandle: true,
    builder: (BuildContext ctx) => RemoteDirectoryPickerSheet(
      initialPath: normalizeRemoteMountPath(initialPath),
      loader: loader,
    ),
  );
}

class RemoteDirectoryPickerSheet extends StatefulWidget {
  const RemoteDirectoryPickerSheet({
    required this.initialPath,
    required this.loader,
    super.key,
  });

  final String initialPath;
  final RemoteDirectoryLoader loader;

  @override
  State<RemoteDirectoryPickerSheet> createState() =>
      _RemoteDirectoryPickerSheetState();
}

class _RemoteDirectoryPickerSheetState
    extends State<RemoteDirectoryPickerSheet> {
  late String _currentPath = widget.initialPath;
  bool _loading = true;
  ExternalRootErrorKind? _errorKind;
  List<RemoteDirectoryEntryView> _entries = const <RemoteDirectoryEntryView>[];

  @override
  void initState() {
    super.initState();
    unawaited(_load(_currentPath));
  }

  Future<void> _load(String path) async {
    setState(() {
      _currentPath = path;
      _loading = true;
      _errorKind = null;
    });
    try {
      final list = await widget.loader(path);
      if (!mounted) return;
      setState(() {
        _entries = list;
        _loading = false;
      });
    } on ExternalRootException catch (e) {
      if (!mounted) return;
      setState(() {
        _errorKind = e.kind;
        _loading = false;
      });
    } on Exception {
      if (!mounted) return;
      setState(() {
        _errorKind = ExternalRootErrorKind.ioError;
        _loading = false;
      });
    }
  }

  void _goUp() {
    if (_currentPath == '/') return;
    final parts = _currentPath.split('/').where((s) => s.isNotEmpty).toList();
    if (parts.length <= 1) {
      unawaited(_load('/'));
      return;
    }
    unawaited(_load('/${parts.sublist(0, parts.length - 1).join('/')}'));
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final folders = _entries
        .where((e) => e.isDirectory)
        .toList(growable: false);
    final comicCount = _entries.where((e) => e.isComicFile).length;

    return SafeArea(
      child: SizedBox(
        height: MediaQuery.sizeOf(context).height * 0.72,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: <Widget>[
            Padding(
              padding: const EdgeInsets.symmetric(
                horizontal: AppSpacing.md,
                vertical: AppSpacing.xs,
              ),
              child: Row(
                children: <Widget>[
                  if (_currentPath != '/')
                    IconButton(
                      key: const Key('remote-dir-up'),
                      icon: const Icon(Icons.arrow_upward),
                      onPressed: _loading ? null : _goUp,
                    ),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: <Widget>[
                        Text(
                          l10n.remoteDirPickerTitle,
                          style: AppTypography.of(context).headline,
                        ),
                        Text(
                          _currentPath,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: Theme.of(context).textTheme.bodySmall,
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
            if (!_loading && _errorKind == null && comicCount > 0)
              Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: AppSpacing.md,
                  vertical: AppSpacing.xs,
                ),
                child: Text(
                  l10n.remoteDirPickerComicCount(comicCount),
                  style: Theme.of(context).textTheme.bodySmall,
                ),
              ),
            const Divider(height: 1),
            Expanded(
              child: _loading
                  ? const Center(child: CircularProgressIndicator())
                  : _errorKind != null
                  ? Center(
                      child: Padding(
                        padding: const EdgeInsets.all(AppSpacing.lg),
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          children: <Widget>[
                            Text(
                              remoteMountErrorText(l10n, _errorKind!),
                              textAlign: TextAlign.center,
                            ),
                            const SizedBox(height: AppSpacing.md),
                            OutlinedButton(
                              onPressed: () => unawaited(_load(_currentPath)),
                              child: Text(l10n.retry),
                            ),
                          ],
                        ),
                      ),
                    )
                  : folders.isEmpty
                  ? Center(
                      child: Text(
                        l10n.remoteDirPickerEmpty,
                        style: Theme.of(context).textTheme.bodyMedium,
                      ),
                    )
                  : ListView.builder(
                      itemCount: folders.length,
                      itemBuilder: (BuildContext context, int index) {
                        final item = folders[index];
                        return ListTile(
                          key: Key('remote-dir-item-${item.name}'),
                          leading: const Icon(Icons.folder_outlined),
                          title: Text(
                            item.name,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                          trailing: const Icon(Icons.chevron_right),
                          onTap: () => unawaited(_load(item.fullPath)),
                        );
                      },
                    ),
            ),
            Padding(
              padding: const EdgeInsets.all(AppSpacing.md),
              child: FilledButton(
                key: const Key('remote-dir-select-current'),
                onPressed: _loading
                    ? null
                    : () => Navigator.of(context).pop(_currentPath),
                child: Text(l10n.remoteDirPickerSelectCurrent),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// 将 [ExternalRootErrorKind] 映射为本地化可操作提示文案。
String remoteMountErrorText(
  AppLocalizations l10n,
  ExternalRootErrorKind kind,
) => switch (kind) {
  ExternalRootErrorKind.authFailed => l10n.remoteMountErrorAuth,
  ExternalRootErrorKind.certificateUntrusted => l10n.remoteMountErrorCert,
  ExternalRootErrorKind.notFound => l10n.remoteMountErrorNotFound,
  ExternalRootErrorKind.unsupported => l10n.remoteMountErrorUnsupported,
  ExternalRootErrorKind.cancelled => l10n.localCenterScanCancelled,
  ExternalRootErrorKind.permissionRevoked => l10n.remoteMountErrorPermission,
  ExternalRootErrorKind.treeIncomplete => l10n.remoteMountErrorIncomplete,
  ExternalRootErrorKind.networkUnreachable => l10n.remoteMountErrorNetwork,
  ExternalRootErrorKind.ioError => l10n.remoteMountErrorIo,
};
