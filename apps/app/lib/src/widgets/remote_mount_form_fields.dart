import 'package:material_ui/material_ui.dart';
import 'package:yomu/l10n/app_localizations.dart';
import 'package:yomu/src/providers/remote_mount_browser_provider.dart';
import 'package:yomu_design_system/yomu_design_system.dart';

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

/// WebDAV 挂载配置表单输入区（主地址、备用地址、凭据、远程路径与名称）。
class WebDavMountFormFields extends StatelessWidget {
  const WebDavMountFormFields({
    required this.primaryUrlCtrl,
    required this.fallbackUrlCtrl,
    required this.userCtrl,
    required this.passCtrl,
    required this.remotePathCtrl,
    required this.nameCtrl,
    required this.busy,
    required this.onBrowseFolder,
    super.key,
  });

  final TextEditingController primaryUrlCtrl;
  final TextEditingController fallbackUrlCtrl;
  final TextEditingController userCtrl;
  final TextEditingController passCtrl;
  final TextEditingController remotePathCtrl;
  final TextEditingController nameCtrl;
  final bool busy;
  final VoidCallback onBrowseFolder;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: <Widget>[
        TextField(
          key: const Key('remote-mount-primary-url'),
          controller: primaryUrlCtrl,
          keyboardType: TextInputType.url,
          decoration: InputDecoration(
            labelText: l10n.remoteMountPrimaryUrl,
            hintText: l10n.remoteMountPrimaryUrlHint,
          ),
        ),
        const SizedBox(height: AppSpacing.sm),
        TextField(
          key: const Key('remote-mount-fallback-url'),
          controller: fallbackUrlCtrl,
          keyboardType: TextInputType.url,
          decoration: InputDecoration(
            labelText: l10n.remoteMountFallbackUrl,
            hintText: l10n.remoteMountFallbackUrlHint,
          ),
        ),
        const SizedBox(height: AppSpacing.sm),
        Row(
          children: <Widget>[
            Expanded(
              child: TextField(
                key: const Key('remote-mount-username'),
                controller: userCtrl,
                decoration: InputDecoration(
                  labelText: l10n.remoteMountUsername,
                ),
              ),
            ),
            const SizedBox(width: AppSpacing.sm),
            Expanded(
              child: TextField(
                key: const Key('remote-mount-password'),
                controller: passCtrl,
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
                controller: remotePathCtrl,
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
          controller: nameCtrl,
          decoration: InputDecoration(labelText: l10n.remoteMountDisplayName),
        ),
      ],
    );
  }
}
