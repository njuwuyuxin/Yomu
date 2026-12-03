import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';
import 'package:yomu/l10n/app_localizations.dart';
import 'package:yomu/src/providers/local_import_provider.dart';
import 'package:yomu/src/widgets/local_import_actions.dart';
import 'package:yomu/src/widgets/wifi_transfer_sheet.dart';
import 'package:yomu_design_system/yomu_design_system.dart';

/// 空书架主导入入口可选的导入方式。
enum LocalImportOption {
  /// 系统文件选择器，可多选 CBZ / ZIP / EPUB / PDF 等文件。
  archiveFiles,

  /// 系统目录选择器，整个文件夹作为一个系列导入。
  comicFolder,

  /// 局域网 Wi-Fi 传书（电脑浏览器上传）。
  wifiTransfer,

  /// 挂载外部目录、智能整理与存储管理的集中入口。
  localLibraryCenter,
}

/// 打开「选择导入方式」面板：先让用户看到全部导入渠道，再跳系统选择器。
///
/// 空书架时如果按钮直接拉起文件选择器，第一次使用的用户会以为「只能导入单个
/// 文件」，完全发现不了文件夹导入与 Wi-Fi 传书。这个面板只负责**选择**，
/// 关闭后再由调用方派发具体动作，避免在面板内嵌套系统选择器。
Future<void> showLocalImportOptionsSheet(
  BuildContext context,
  WidgetRef ref,
) async {
  final option = await showModalBottomSheet<LocalImportOption>(
    context: context,
    useRootNavigator: true,
    isScrollControlled: true,
    useSafeArea: true,
    showDragHandle: true,
    builder: (BuildContext context) => const LocalImportOptionsSheet(),
  );
  if (option == null || !context.mounted) return;
  await runLocalImportOption(context, ref, option);
}

/// 派发用户在导入面板里选中的方式。
Future<void> runLocalImportOption(
  BuildContext context,
  WidgetRef ref,
  LocalImportOption option,
) async {
  switch (option) {
    case LocalImportOption.archiveFiles:
      await runLocalArchiveImport(context, ref);
    case LocalImportOption.comicFolder:
      await runLocalFolderImport(context, ref);
    case LocalImportOption.wifiTransfer:
      await showWifiTransferSheet(context);
    case LocalImportOption.localLibraryCenter:
      if (GoRouter.maybeOf(context) != null) {
        await context.push('/local-library');
      }
  }
}

/// 导入方式选择面板：三种本机导入渠道 + 一个「更多方式」管理中心入口。
class LocalImportOptionsSheet extends ConsumerWidget {
  const LocalImportOptionsSheet({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = AppLocalizations.of(context);
    final theme = Theme.of(context);
    final typography = AppTypography.of(context);
    final busy = ref.watch(localImportProvider.select((state) => state.busy));

    void pick(LocalImportOption option, {bool enabled = true}) {
      if (!enabled) return;
      // 面板退场动画期间再次点击不应把下面的页面也 pop 掉。
      final route = ModalRoute.of(context);
      if (route != null && !route.isCurrent) return;
      Navigator.of(context).pop(option);
    }

    return SafeArea(
      top: false,
      child: SingleChildScrollView(
        key: const Key('local-import-options-sheet'),
        padding: const EdgeInsets.only(bottom: AppSpacing.lg),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: <Widget>[
            Padding(
              padding: const EdgeInsets.fromLTRB(
                AppSpacing.md,
                0,
                AppSpacing.md,
                AppSpacing.sm,
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: <Widget>[
                  Text(l10n.importOptionsTitle, style: typography.headline),
                  const SizedBox(height: AppSpacing.xxs),
                  Text(
                    l10n.importOptionsSubtitle,
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: theme.colorScheme.onSurfaceVariant,
                    ),
                  ),
                ],
              ),
            ),
            AppListGroup(
              header: l10n.importOptionsLocalHeader,
              children: <Widget>[
                ListTile(
                  key: const Key('import-option-files'),
                  leading: const Icon(Icons.folder_zip_outlined),
                  title: Text(l10n.importArchiveFiles),
                  subtitle: Text(l10n.importArchiveFilesHint),
                  enabled: !busy,
                  onTap: busy
                      ? null
                      : () => pick(LocalImportOption.archiveFiles),
                ),
                ListTile(
                  key: const Key('import-option-folder'),
                  leading: const Icon(Icons.create_new_folder_outlined),
                  title: Text(l10n.importComicFolder),
                  subtitle: Text(l10n.importComicFolderHint),
                  enabled: !busy,
                  onTap: busy
                      ? null
                      : () => pick(LocalImportOption.comicFolder),
                ),
                ListTile(
                  key: const Key('import-option-wifi'),
                  leading: const Icon(Icons.wifi_tethering),
                  title: Text(l10n.wifiTransferMenu),
                  subtitle: Text(l10n.localCenterWifiHint),
                  onTap: () => pick(LocalImportOption.wifiTransfer),
                ),
              ],
            ),
            AppListGroup(
              header: l10n.importOptionsAdvancedHeader,
              children: <Widget>[
                ListTile(
                  key: const Key('import-option-local-center'),
                  leading: const Icon(Icons.folder_copy_outlined),
                  title: Text(l10n.localLibraryCenterTitle),
                  subtitle: Text(l10n.importOptionsLocalCenterHint),
                  trailing: const Icon(Icons.chevron_right),
                  onTap: () => pick(LocalImportOption.localLibraryCenter),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}
