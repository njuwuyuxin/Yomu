import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';
import 'package:yomu/l10n/app_localizations.dart';
import 'package:yomu/src/providers/local_import_provider.dart';
import 'package:yomu/src/providers/local_library_center_provider.dart';
import 'package:yomu/src/widgets/archive_password_dialog.dart';
import 'package:yomu/src/widgets/local_auto_organize_sheet.dart';
import 'package:yomu/src/widgets/local_mounted_root_tile.dart';
import 'package:yomu/src/widgets/local_scan_status_banners.dart';
import 'package:yomu/src/widgets/remote_mount_setup_sheet.dart';
import 'package:yomu/src/widgets/source_group_bar.dart';
import 'package:yomu/src/widgets/wifi_transfer_sheet.dart';
import 'package:yomu_design_system/yomu_design_system.dart';

/// 「本地书库管理中心」（LMB-09 / ADR 0012）：
/// 集中管理本地与网络外部原位挂载目录（Android SAF / iOS Bookmark / WebDAV / SMB）、
/// 增量扫描、`.nomedia` 保护、Wi-Fi 传书与沙盒占用统计。
class LocalLibraryCenterScreen extends ConsumerWidget {
  const LocalLibraryCenterScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = AppLocalizations.of(context);
    final scanState = ref.watch(localLibraryScanProvider);
    final scanController = ref.read(localLibraryScanProvider.notifier);
    final roots =
        ref.watch(mountedRootsProvider).value ?? const <MountedRootSummary>[];
    final usage = ref.watch(localStorageUsageProvider).value;

    return Scaffold(
      body: GlassPageBackground(
        child: CustomScrollView(
          key: const Key('local-library-center-scroll'),
          slivers: <Widget>[
            GlassHeaderSliver(
              header: GlassHeader(
                bar: GlassSurface(
                  shape: AppShapes.of(context, AppShapes.bar),
                  child: Row(
                    children: <Widget>[
                      IconButton(
                        key: const Key('local-center-back'),
                        tooltip: MaterialLocalizations.of(context)
                            .backButtonTooltip,
                        onPressed: () {
                          if (Navigator.of(context).canPop()) {
                            Navigator.of(context).pop();
                          }
                        },
                        icon: const Icon(Icons.chevron_left),
                      ),
                      Expanded(
                        child: Text(
                          l10n.localLibraryCenterTitle,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: AppTypography.of(context).headline,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
            SliverPadding(
              padding: const EdgeInsets.only(bottom: AppSpacing.xl),
              sliver: SliverList.list(
                children: <Widget>[
                  if (scanState.scanning)
                    LocalScanProgressBanner(
                      state: scanState,
                      l10n: l10n,
                      onCancel: scanController.cancelScan,
                      onDetails: () => _openScanDetails(context),
                    ),
                  if (!scanState.scanning && scanState.lastError != null)
                    LocalScanErrorBanner(
                      l10n: l10n,
                      errorKind: scanState.lastErrorKind,
                      onDetails: () => _openScanDetails(context),
                    ),
                  if (!scanState.scanning && scanState.lastSummary != null)
                    LocalScanSummaryBanner(
                      summary: scanState.lastSummary!,
                      l10n: l10n,
                      onDetails: () => _openScanDetails(context),
                    ),
                  AppListGroup(
                    header: l10n.localCenterQuickActions,
                    children: <Widget>[
                      ListTile(
                        key: const Key('local-center-mount-root'),
                        leading: const Icon(Icons.drive_folder_upload_outlined),
                        title: Text(l10n.localCenterMountFolder),
                        subtitle: Text(l10n.localCenterMountFolderHint),
                        trailing: const Icon(Icons.chevron_right),
                        enabled: !scanState.scanning,
                        onTap: () =>
                            unawaited(scanController.mountExternalDirectory()),
                      ),
                      ListTile(
                        key: const Key('local-center-mount-remote'),
                        leading: const Icon(Icons.cloud_queue_outlined),
                        title: Text(l10n.localCenterMountRemote),
                        subtitle: Text(l10n.localCenterMountRemoteHint),
                        trailing: const Icon(Icons.chevron_right),
                        enabled: !scanState.scanning,
                        onTap: () =>
                            unawaited(showRemoteMountSetupSheet(context)),
                      ),
                      ListTile(
                        key: const Key('local-center-scan-all'),
                        leading: const Icon(Icons.sync),
                        title: Text(l10n.localCenterScanAll),
                        subtitle: Text(l10n.localCenterScanAllHint),
                        enabled: !scanState.scanning,
                        onTap: () => unawaited(scanController.scanAllRoots()),
                      ),
                      ListTile(
                        key: const Key('local-center-auto-organize'),
                        leading: const Icon(Icons.auto_fix_high_outlined),
                        title: Text(l10n.autoOrganizeSeries),
                        subtitle: Text(l10n.autoOrganizeSeriesHint),
                        trailing: const Icon(Icons.chevron_right),
                        enabled: !scanState.scanning,
                        onTap: () =>
                            unawaited(showLocalAutoOrganizeSheet(context, ref)),
                      ),
                      ListTile(
                        key: const Key('local-center-wifi'),
                        leading: const Icon(Icons.wifi_tethering),
                        title: Text(l10n.wifiTransferMenu),
                        subtitle: Text(l10n.localCenterWifiHint),
                        trailing: const Icon(Icons.chevron_right),
                        onTap: () => unawaited(showWifiTransferSheet(context)),
                      ),
                      ListTile(
                        key: const Key('local-center-import-files'),
                        leading: const Icon(Icons.folder_zip_outlined),
                        title: Text(l10n.importArchiveFiles),
                        trailing: const Icon(Icons.chevron_right),
                        onTap: () =>
                            unawaited(runLocalArchiveImport(context, ref)),
                      ),
                      ListTile(
                        key: const Key('local-center-password-dict'),
                        leading: const Icon(Icons.vpn_key_outlined),
                        title: Text(l10n.passwordDictionaryTitle),
                        subtitle: Text(l10n.passwordDictionarySubtitle),
                        trailing: const Icon(Icons.chevron_right),
                        onTap: () =>
                            unawaited(showPasswordDictionarySheet(context)),
                      ),
                    ],
                  ),
                  AppListGroup(
                    key: const Key('local-center-roots-group'),
                    header: l10n.localCenterMountedRoots,
                    children: roots.isEmpty
                        ? <Widget>[
                            ListTile(
                              key: const Key('local-center-roots-empty'),
                              leading: const Icon(Icons.folder_off_outlined),
                              title: Text(l10n.localCenterNoMountedRoots),
                              subtitle: Text(
                                l10n.localCenterNoMountedRootsHint,
                              ),
                            ),
                          ]
                        : <Widget>[
                            for (final root in roots)
                              LocalMountedRootTile(
                                root: root,
                                scanning: scanState.scanning,
                                onEdit: root.kind.isRemote
                                    ? () => unawaited(
                                        showRemoteMountSetupSheet(
                                          context,
                                          existing: root,
                                        ),
                                      )
                                    : null,
                                onRescan: () => unawaited(
                                  scanController.scanSingleRoot(
                                    root.toExternalRoot(),
                                  ),
                                ),
                                onEnsureNomedia: () => unawaited(
                                  scanController.ensureNomedia(root),
                                ),
                                onUnmount: () => unawaited(
                                  confirmUnmountExternalRoot(
                                    context,
                                    ref,
                                    root,
                                  ),
                                ),
                              ),
                          ],
                  ),
                  AppListGroup(
                    header: l10n.storage,
                    children: <Widget>[
                      ListTile(
                        key: const Key('local-center-storage-summary'),
                        leading: const Icon(Icons.sd_storage_outlined),
                        title: Text(l10n.localComicsStorage),
                        subtitle: Text(
                          usage == null
                              ? '—'
                              : l10n.localComicsUsage(
                                  usage.entries,
                                  usage.humanSize,
                                ),
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

void _openScanDetails(BuildContext context) {
  unawaited(context.push('/local-library/scan-details'));
}
