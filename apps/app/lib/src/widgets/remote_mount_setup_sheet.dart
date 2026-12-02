import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:yomu/l10n/app_localizations.dart';
import 'package:yomu/src/providers/local_library_center_provider.dart';
import 'package:yomu/src/providers/remote_mount_browser_provider.dart';
import 'package:yomu/src/widgets/remote_directory_picker_sheet.dart';
import 'package:yomu/src/widgets/remote_mount_form_fields.dart';
import 'package:yomu_design_system/yomu_design_system.dart';
import 'package:yomu_platform/yomu_platform.dart';

/// 打开「挂载 / 编辑网络目录（WebDAV / SMB）」配置弹窗。
Future<void> showRemoteMountSetupSheet(
  BuildContext context, {
  MountedRootSummary? existing,
}) {
  return showModalBottomSheet<void>(
    context: context,
    useRootNavigator: true,
    isScrollControlled: true,
    showDragHandle: true,
    builder: (BuildContext _) => RemoteMountSetupSheet(existing: existing),
  );
}

class RemoteMountSetupSheet extends ConsumerStatefulWidget {
  const RemoteMountSetupSheet({this.existing, super.key});

  final MountedRootSummary? existing;

  @override
  ConsumerState<RemoteMountSetupSheet> createState() =>
      _RemoteMountSetupSheetState();
}

class _RemoteMountSetupSheetState extends ConsumerState<RemoteMountSetupSheet> {
  late ExternalRootKind _protocol =
      widget.existing?.kind == ExternalRootKind.smb
      ? ExternalRootKind.smb
      : ExternalRootKind.webdav;

  late final RemoteMountFormDraft _draft = RemoteMountFormDraft(
    existing: widget.existing,
  );
  bool _busy = false;
  String? _statusMessage;
  bool _statusIsError = false;

  @override
  void initState() {
    super.initState();
    final existing = widget.existing;
    if (existing != null) unawaited(_prefillCredentials(existing.id));
  }

  Future<void> _prefillCredentials(String rootId) async {
    final creds = await ref
        .read(remoteMountActionsProvider)
        .loadCredentials(rootId);
    if (!mounted) return;
    _draft.user.text = creds.username;
    _draft.pass.text = creds.password;
  }

  @override
  void dispose() {
    _draft.dispose();
    super.dispose();
  }

  Future<bool> _probeConnection() async {
    final l10n = AppLocalizations.of(context);
    final actions = ref.read(remoteMountActionsProvider);
    setState(() {
      _busy = true;
      _statusMessage = null;
      _statusIsError = false;
    });
    RemoteProbeViewResult res;
    if (_protocol == ExternalRootKind.smb) {
      final cfg = _draft.smbConfig();
      if (cfg == null) {
        setState(() => _busy = false);
        return false;
      }
      res = await actions.testSmb(
        config: cfg,
        credentials: _draft.credentials(),
      );
    } else {
      final baseUrl = _draft.primaryUrl.text.trim();
      if (baseUrl.isEmpty) {
        setState(() => _busy = false);
        return false;
      }
      res = await actions.testWebDav(
        baseUrl: baseUrl,
        remotePath: normalizeRemoteMountPath(_draft.remotePath.text),
        credentials: _draft.credentials(),
        pinnedFingerprint: _draft.pinnedFingerprint,
      );
      if (mounted &&
          !res.ok &&
          res.certificatePrompt != null &&
          res.certificateSha256 != null) {
        final trusted = await confirmRemoteCertificateTrust(
          context,
          res.certificatePrompt!,
        );
        if (mounted && trusted) {
          _draft.pinnedFingerprint = res.certificateSha256;
          res = await actions.testWebDav(
            baseUrl: baseUrl,
            remotePath: normalizeRemoteMountPath(_draft.remotePath.text),
            credentials: _draft.credentials(),
            pinnedFingerprint: _draft.pinnedFingerprint,
          );
        }
      }
    }
    if (!mounted) return false;
    setState(() {
      _busy = false;
      _statusIsError = !res.ok;
      _statusMessage = res.ok
          ? l10n.remoteMountConnected
          : remoteMountErrorText(
              l10n,
              res.errorKind ?? ExternalRootErrorKind.networkUnreachable,
            );
    });
    return res.ok;
  }

  Future<void> _browseRemoteFolder() async {
    if (!await _probeConnection() || !mounted) return;
    final actions = ref.read(remoteMountActionsProvider);
    final creds = _draft.credentials();
    final RemoteDirectoryLoader loader;
    if (_protocol == ExternalRootKind.smb) {
      final cfg = _draft.smbConfig();
      if (cfg == null) return;
      loader = (String path) => actions.listSmbChildren(
        config: cfg,
        credentials: creds,
        remotePath: path,
      );
    } else {
      final baseUrl = _draft.primaryUrl.text.trim();
      loader = (String path) => actions.listWebDavChildren(
        baseUrl: baseUrl,
        remotePath: path,
        credentials: creds,
        pinnedFingerprint: _draft.pinnedFingerprint,
      );
    }
    final selected = await showRemoteDirectoryPickerSheet(
      context,
      initialPath: _draft.remotePath.text,
      loader: loader,
    );
    if (selected != null && mounted) {
      setState(() {
        _draft.remotePath.text = selected;
        if (_draft.name.text.trim().isEmpty && selected != '/') {
          _draft.name.text = selected.split('/').last;
        }
      });
    }
  }

  Future<void> _saveAndMount() async {
    final root = _draft.buildRoot(
      protocol: _protocol,
      existingId: widget.existing?.id,
    );
    if (root == null) return;
    final scanController = ref.read(localLibraryScanProvider.notifier);
    Navigator.of(context).pop();
    await scanController.saveRemoteMountedRoot(
      root,
      credentials: _draft.credentials(),
      scanNow: true,
    );
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final isEdit = widget.existing != null;
    final bottomInset = MediaQuery.viewInsetsOf(context).bottom;

    return SafeArea(
      child: Padding(
        padding: EdgeInsets.fromLTRB(
          AppSpacing.md,
          0,
          AppSpacing.md,
          AppSpacing.md + bottomInset,
        ),
        child: SingleChildScrollView(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              Text(
                isEdit ? l10n.remoteMountEditTitle : l10n.remoteMountTitle,
                style: AppTypography.of(context).headline,
              ),
              const SizedBox(height: AppSpacing.md),
              if (!isEdit) ...<Widget>[
                SegmentedButton<ExternalRootKind>(
                  key: const Key('remote-mount-protocol-switch'),
                  segments: <ButtonSegment<ExternalRootKind>>[
                    ButtonSegment<ExternalRootKind>(
                      value: ExternalRootKind.webdav,
                      label: Text(l10n.remoteMountProtocolWebDav),
                      icon: const Icon(Icons.cloud_outlined),
                    ),
                    ButtonSegment<ExternalRootKind>(
                      value: ExternalRootKind.smb,
                      label: Text(l10n.remoteMountProtocolSmb),
                      icon: const Icon(Icons.dns_outlined),
                    ),
                  ],
                  selected: <ExternalRootKind>{_protocol},
                  onSelectionChanged: (Set<ExternalRootKind> next) {
                    if (next.isEmpty) return;
                    setState(() {
                      _protocol = next.first;
                      _statusMessage = null;
                    });
                  },
                ),
                const SizedBox(height: AppSpacing.md),
              ],
              RemoteMountProtocolFields(
                protocol: _protocol,
                draft: _draft,
                busy: _busy,
                onBrowseFolder: () => unawaited(_browseRemoteFolder()),
              ),
              if (_statusMessage != null) ...<Widget>[
                const SizedBox(height: AppSpacing.sm),
                Text(
                  _statusMessage!,
                  key: const Key('remote-mount-status'),
                  style: Theme.of(context).textTheme.bodySmall?.copyWith(
                    color: _statusIsError
                        ? Theme.of(context).colorScheme.error
                        : Theme.of(context).colorScheme.primary,
                  ),
                ),
              ],
              const SizedBox(height: AppSpacing.md),
              Row(
                children: <Widget>[
                  OutlinedButton(
                    key: const Key('remote-mount-test-btn'),
                    onPressed: _busy
                        ? null
                        : () => unawaited(_probeConnection()),
                    child: Text(l10n.remoteMountTestConnection),
                  ),
                  const SizedBox(width: AppSpacing.sm),
                  Expanded(
                    child: FilledButton(
                      key: const Key('remote-mount-save-btn'),
                      onPressed: _busy ? null : _saveAndMount,
                      child: Text(
                        isEdit
                            ? l10n.remoteMountSaveChanges
                            : l10n.remoteMountSaveAndScan,
                      ),
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}
