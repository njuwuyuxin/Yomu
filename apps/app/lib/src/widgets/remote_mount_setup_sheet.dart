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
    builder: (BuildContext _) => _RemoteMountSetupSheet(existing: existing),
  );
}

class _RemoteMountSetupSheet extends ConsumerStatefulWidget {
  const _RemoteMountSetupSheet({this.existing});

  final MountedRootSummary? existing;

  @override
  ConsumerState<_RemoteMountSetupSheet> createState() =>
      _RemoteMountSetupSheetState();
}

class _RemoteMountSetupSheetState
    extends ConsumerState<_RemoteMountSetupSheet> {
  late ExternalRootKind _protocol =
      widget.existing?.kind == ExternalRootKind.smb
      ? ExternalRootKind.smb
      : ExternalRootKind.webdav;

  final TextEditingController _nameCtrl = TextEditingController();
  final TextEditingController _primaryUrlCtrl = TextEditingController();
  final TextEditingController _fallbackUrlCtrl = TextEditingController();
  final TextEditingController _remotePathCtrl = TextEditingController(
    text: '/',
  );
  final TextEditingController _userCtrl = TextEditingController();
  final TextEditingController _passCtrl = TextEditingController();

  String? _pinnedFingerprint;
  bool _busy = false;
  String? _statusMessage;
  bool _statusIsError = false;

  @override
  void initState() {
    super.initState();
    final existing = widget.existing;
    if (existing != null) {
      _nameCtrl.text = existing.displayName;
      if (existing.kind == ExternalRootKind.webdav) {
        final cfg = WebDavMountConfig.tryParse(
          existing.configJson,
          fallbackUri: existing.uriOrBookmark,
        );
        if (cfg != null) {
          _primaryUrlCtrl.text = cfg.primaryUrl;
          _fallbackUrlCtrl.text = cfg.fallbackUrl ?? '';
          _remotePathCtrl.text = cfg.remotePath;
          _pinnedFingerprint = cfg.certificateFingerprint;
        }
      }
      unawaited(_prefillCredentials(existing.id));
    }
  }

  Future<void> _prefillCredentials(String rootId) async {
    final creds = await ref
        .read(remoteMountActionsProvider)
        .loadCredentials(rootId);
    if (!mounted) return;
    _userCtrl.text = creds.username;
    _passCtrl.text = creds.password;
  }

  @override
  void dispose() {
    _nameCtrl.dispose();
    _primaryUrlCtrl.dispose();
    _fallbackUrlCtrl.dispose();
    _remotePathCtrl.dispose();
    _userCtrl.dispose();
    _passCtrl.dispose();
    super.dispose();
  }

  MountCredentials _currentCredentials() => MountCredentials(
    username: _userCtrl.text.trim(),
    password: _passCtrl.text,
  );

  Future<bool> _probeWebDav() async {
    final l10n = AppLocalizations.of(context);
    final baseUrl = _primaryUrlCtrl.text.trim();
    if (baseUrl.isEmpty) return false;
    setState(() {
      _busy = true;
      _statusMessage = null;
      _statusIsError = false;
    });
    final actions = ref.read(remoteMountActionsProvider);
    var res = await actions.testWebDav(
      baseUrl: baseUrl,
      remotePath: normalizeRemoteMountPath(_remotePathCtrl.text),
      credentials: _currentCredentials(),
      pinnedFingerprint: _pinnedFingerprint,
    );
    if (!mounted) return false;

    if (!res.ok &&
        res.certificatePrompt != null &&
        res.certificateSha256 != null) {
      final trusted = await confirmRemoteCertificateTrust(
        context,
        res.certificatePrompt!,
      );
      if (!mounted) return false;
      if (trusted) {
        _pinnedFingerprint = res.certificateSha256;
        res = await actions.testWebDav(
          baseUrl: baseUrl,
          remotePath: normalizeRemoteMountPath(_remotePathCtrl.text),
          credentials: _currentCredentials(),
          pinnedFingerprint: _pinnedFingerprint,
        );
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
    final baseUrl = _primaryUrlCtrl.text.trim();
    if (baseUrl.isEmpty) return;
    final ok = await _probeWebDav();
    if (!ok || !mounted) return;
    final actions = ref.read(remoteMountActionsProvider);
    final selected = await showRemoteDirectoryPickerSheet(
      context,
      initialPath: _remotePathCtrl.text,
      loader: (String path) => actions.listWebDavChildren(
        baseUrl: baseUrl,
        remotePath: path,
        credentials: _currentCredentials(),
        pinnedFingerprint: _pinnedFingerprint,
      ),
    );
    if (selected != null && mounted) {
      setState(() {
        _remotePathCtrl.text = selected;
        if (_nameCtrl.text.trim().isEmpty && selected != '/') {
          _nameCtrl.text = selected.split('/').last;
        }
      });
    }
  }

  Future<void> _saveAndMount() async {
    if (_protocol == ExternalRootKind.smb) {
      final l10n = AppLocalizations.of(context);
      setState(() {
        _statusMessage = l10n.remoteMountErrorUnsupported;
        _statusIsError = true;
      });
      return;
    }
    final baseUrl = _primaryUrlCtrl.text.trim();
    if (baseUrl.isEmpty) return;
    final normPath = normalizeRemoteMountPath(_remotePathCtrl.text);
    final fb = _fallbackUrlCtrl.text.trim();
    final cfg = WebDavMountConfig(
      primaryUrl: baseUrl,
      fallbackUrl: fb.isEmpty ? null : fb,
      remotePath: normPath,
      certificateFingerprint: _pinnedFingerprint,
    );
    final fallbackName = normPath != '/'
        ? normPath.split('/').last
        : (Uri.tryParse(baseUrl)?.host ?? 'WebDAV');
    final displayName = _nameCtrl.text.trim().isEmpty
        ? fallbackName
        : _nameCtrl.text.trim();
    final rootId =
        widget.existing?.id ??
        'root_wd_${DateTime.now().microsecondsSinceEpoch}';
    final root = MountedExternalRoot(
      id: rootId,
      displayName: displayName,
      uriOrBookmark: cfg.toCanonicalUri(),
      kind: ExternalRootKind.webdav,
      configJson: cfg.toJsonString(),
    );

    final scanController = ref.read(localLibraryScanProvider.notifier);
    final nav = Navigator.of(context);
    nav.pop();
    await scanController.saveRemoteMountedRoot(
      root,
      credentials: _currentCredentials(),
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
              WebDavMountFormFields(
                primaryUrlCtrl: _primaryUrlCtrl,
                fallbackUrlCtrl: _fallbackUrlCtrl,
                userCtrl: _userCtrl,
                passCtrl: _passCtrl,
                remotePathCtrl: _remotePathCtrl,
                nameCtrl: _nameCtrl,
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
                    onPressed: _busy ? null : () => unawaited(_probeWebDav()),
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
