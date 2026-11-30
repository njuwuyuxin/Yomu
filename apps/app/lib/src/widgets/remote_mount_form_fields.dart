import 'package:material_ui/material_ui.dart';
import 'package:yomu/l10n/app_localizations.dart';
import 'package:yomu/src/providers/local_library_center_provider.dart';
import 'package:yomu/src/providers/remote_mount_browser_provider.dart';
import 'package:yomu_design_system/yomu_design_system.dart';
import 'package:yomu_platform/yomu_platform.dart';

/// 挂载配置表单的全部文本控制器集合（统一初始化、回填、构建与释放）。
final class RemoteMountFormDraft {
  RemoteMountFormDraft({MountedRootSummary? existing}) {
    if (existing == null) return;
    name.text = existing.displayName;
    if (existing.kind == ExternalRootKind.webdav) {
      final cfg = WebDavMountConfig.tryParse(
        existing.configJson,
        fallbackUri: existing.uriOrBookmark,
      );
      if (cfg != null) {
        primaryUrl.text = cfg.primaryUrl;
        fallbackUrl.text = cfg.fallbackUrl ?? '';
        remotePath.text = cfg.remotePath;
        pinnedFingerprint = cfg.certificateFingerprint;
      }
    } else if (existing.kind == ExternalRootKind.smb) {
      final cfg = SmbMountConfig.tryParse(
        existing.configJson,
        fallbackUri: existing.uriOrBookmark,
      );
      if (cfg != null) {
        smbHost.text = cfg.host;
        smbPort.text = '${cfg.port}';
        smbShare.text = cfg.shareName;
        smbDomain.text = cfg.domain;
        remotePath.text = cfg.remotePath;
      }
    }
  }

  final name = TextEditingController();
  final primaryUrl = TextEditingController();
  final fallbackUrl = TextEditingController();
  final smbHost = TextEditingController();
  final smbPort = TextEditingController(text: '445');
  final smbShare = TextEditingController();
  final smbDomain = TextEditingController();
  final remotePath = TextEditingController(text: '/');
  final user = TextEditingController();
  final pass = TextEditingController();
  String? pinnedFingerprint;

  MountCredentials credentials() =>
      MountCredentials(username: user.text.trim(), password: pass.text);

  SmbMountConfig? smbConfig() {
    final host = smbHost.text.trim();
    final share = smbShare.text.trim();
    if (host.isEmpty || share.isEmpty) return null;
    final port = int.tryParse(smbPort.text.trim()) ?? 445;
    return SmbMountConfig(
      host: host,
      port: port > 0 && port <= 65535 ? port : 445,
      shareName: share,
      domain: smbDomain.text.trim(),
      remotePath: normalizeRemoteMountPath(remotePath.text),
    );
  }

  MountedExternalRoot? buildRoot({
    required ExternalRootKind protocol,
    String? existingId,
  }) {
    final normPath = normalizeRemoteMountPath(remotePath.text);
    if (protocol == ExternalRootKind.smb) {
      final cfg = smbConfig();
      if (cfg == null) return null;
      final fallbackName = normPath != '/'
          ? normPath.split('/').last
          : cfg.shareName;
      return MountedExternalRoot(
        id: existingId ?? 'root_smb_${DateTime.now().microsecondsSinceEpoch}',
        displayName: name.text.trim().isEmpty ? fallbackName : name.text.trim(),
        uriOrBookmark: cfg.toCanonicalUri(),
        kind: ExternalRootKind.smb,
        configJson: cfg.toJsonString(),
      );
    }
    final baseUrl = primaryUrl.text.trim();
    if (baseUrl.isEmpty) return null;
    final fb = fallbackUrl.text.trim();
    final cfg = WebDavMountConfig(
      primaryUrl: baseUrl,
      fallbackUrl: fb.isEmpty ? null : fb,
      remotePath: normPath,
      certificateFingerprint: pinnedFingerprint,
    );
    final fallbackName = normPath != '/'
        ? normPath.split('/').last
        : (Uri.tryParse(baseUrl)?.host ?? 'WebDAV');
    return MountedExternalRoot(
      id: existingId ?? 'root_wd_${DateTime.now().microsecondsSinceEpoch}',
      displayName: name.text.trim().isEmpty ? fallbackName : name.text.trim(),
      uriOrBookmark: cfg.toCanonicalUri(),
      kind: ExternalRootKind.webdav,
      configJson: cfg.toJsonString(),
    );
  }

  void dispose() {
    for (final c in <TextEditingController>[
      name,
      primaryUrl,
      fallbackUrl,
      smbHost,
      smbPort,
      smbShare,
      smbDomain,
      remotePath,
      user,
      pass,
    ]) {
      c.dispose();
    }
  }
}

/// 弹窗询问用户是否信任远程 WebDAV 服务器的自签名 HTTPS 证书（TOFU）。
Future<bool> confirmRemoteCertificateTrust(
  BuildContext context,
  CertificatePrompt cert,
) async {
  final l10n = AppLocalizations.of(context);
  final accepted = await showDialog<bool>(
    context: context,
    builder: (BuildContext ctx) => AlertDialog(
      title: Text(l10n.remoteMountCertDialogTitle),
      content: Text(
        l10n.remoteMountCertDialogBody(
          cert.commonName,
          cert.issuerName,
          cert.fingerprint,
        ),
      ),
      actions: <Widget>[
        TextButton(
          onPressed: () => Navigator.of(ctx).pop(false),
          child: Text(l10n.cancel),
        ),
        FilledButton(
          key: const Key('remote-cert-trust-confirm'),
          onPressed: () => Navigator.of(ctx).pop(true),
          child: Text(l10n.remoteMountCertTrustAction),
        ),
      ],
    ),
  );
  return accepted == true;
}

/// WebDAV / SMB 共用输入区（根据协议切换地址/共享字段，统一展示凭据、目录与名称）。
class RemoteMountProtocolFields extends StatelessWidget {
  const RemoteMountProtocolFields({
    required this.protocol,
    required this.draft,
    required this.busy,
    required this.onBrowseFolder,
    super.key,
  });

  final ExternalRootKind protocol;
  final RemoteMountFormDraft draft;
  final bool busy;
  final VoidCallback onBrowseFolder;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: <Widget>[
        if (protocol == ExternalRootKind.smb) ...<Widget>[
          Row(
            children: <Widget>[
              Expanded(
                flex: 3,
                child: TextField(
                  key: const Key('remote-mount-smb-host'),
                  controller: draft.smbHost,
                  decoration: InputDecoration(
                    labelText: l10n.remoteMountHost,
                    hintText: l10n.remoteMountHostHint,
                  ),
                ),
              ),
              const SizedBox(width: AppSpacing.sm),
              Expanded(
                child: TextField(
                  key: const Key('remote-mount-smb-port'),
                  controller: draft.smbPort,
                  keyboardType: TextInputType.number,
                  decoration: InputDecoration(labelText: l10n.remoteMountPort),
                ),
              ),
            ],
          ),
          const SizedBox(height: AppSpacing.sm),
          Row(
            children: <Widget>[
              Expanded(
                flex: 2,
                child: TextField(
                  key: const Key('remote-mount-smb-share'),
                  controller: draft.smbShare,
                  decoration: InputDecoration(
                    labelText: l10n.remoteMountShare,
                    hintText: l10n.remoteMountShareHint,
                  ),
                ),
              ),
              const SizedBox(width: AppSpacing.sm),
              Expanded(
                child: TextField(
                  key: const Key('remote-mount-smb-domain'),
                  controller: draft.smbDomain,
                  decoration: InputDecoration(
                    labelText: l10n.remoteMountDomain,
                  ),
                ),
              ),
            ],
          ),
        ] else ...<Widget>[
          TextField(
            key: const Key('remote-mount-primary-url'),
            controller: draft.primaryUrl,
            keyboardType: TextInputType.url,
            decoration: InputDecoration(
              labelText: l10n.remoteMountPrimaryUrl,
              hintText: l10n.remoteMountPrimaryUrlHint,
            ),
          ),
          const SizedBox(height: AppSpacing.sm),
          TextField(
            key: const Key('remote-mount-fallback-url'),
            controller: draft.fallbackUrl,
            keyboardType: TextInputType.url,
            decoration: InputDecoration(
              labelText: l10n.remoteMountFallbackUrl,
              hintText: l10n.remoteMountFallbackUrlHint,
            ),
          ),
        ],
        const SizedBox(height: AppSpacing.sm),
        Row(
          children: <Widget>[
            Expanded(
              child: TextField(
                key: const Key('remote-mount-username'),
                controller: draft.user,
                decoration: InputDecoration(
                  labelText: l10n.remoteMountUsername,
                ),
              ),
            ),
            const SizedBox(width: AppSpacing.sm),
            Expanded(
              child: TextField(
                key: const Key('remote-mount-password'),
                controller: draft.pass,
                obscureText: true,
                decoration: InputDecoration(
                  labelText: l10n.remoteMountPassword,
                ),
              ),
            ),
          ],
        ),
        const SizedBox(height: AppSpacing.sm),
        Row(
          children: <Widget>[
            Expanded(
              child: TextField(
                key: const Key('remote-mount-remote-path'),
                controller: draft.remotePath,
                decoration: InputDecoration(
                  labelText: l10n.remoteMountRemotePath,
                ),
              ),
            ),
            const SizedBox(width: AppSpacing.xs),
            OutlinedButton.icon(
              key: const Key('remote-mount-browse-btn'),
              onPressed: busy ? null : onBrowseFolder,
              icon: const Icon(Icons.folder_open_outlined),
              label: Text(l10n.remoteMountBrowseFolder),
            ),
          ],
        ),
        const SizedBox(height: AppSpacing.sm),
        TextField(
          key: const Key('remote-mount-display-name'),
          controller: draft.name,
          decoration: InputDecoration(labelText: l10n.remoteMountDisplayName),
        ),
      ],
    );
  }
}
