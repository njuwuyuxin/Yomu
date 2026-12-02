import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:yomu_design_system/yomu_design_system.dart';
import 'package:yomu/l10n/app_localizations.dart';
import 'package:yomu/src/providers/cache_providers.dart';
import 'package:yomu/src/providers/download_providers.dart';
import 'package:yomu/src/providers/local_import_provider.dart';
import 'package:yomu/src/providers/local_storage_provider.dart';
import 'package:yomu/src/providers/settings_provider.dart';
import 'package:yomu/src/widgets/download_settings_section.dart';
import 'package:yomu/src/widgets/settings_backup_section.dart';
import 'package:yomu/src/widgets/settings_library_reading_sections.dart';
import 'package:yomu/src/widgets/settings_update_section.dart';
import 'package:yomu/src/session/server_store.dart';
import 'package:yomu/src/session/session_controller.dart';
import 'package:material_ui/material_ui.dart';

/// 设置页：外观 + 多服务器 + 存储 + 关于。
///
/// 版式按 iOS 的"inset grouped"：每个分组是一张圆角卡（[AppListGroup]），
/// 分组说明留在卡外；主题/语言用玻璃分段控件，与书架、导航条同一套材质。
class SettingsScreen extends ConsumerWidget {
  const SettingsScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = AppLocalizations.of(context);
    final settings = ref.watch(settingsProvider);
    final controller = ref.read(settingsProvider.notifier);
    final session = ref.watch(sessionProvider);
    final current = session is SessionConnected ? session.server : null;
    final servers =
        ref.watch(serverListProvider).value ?? const <StoredServer>[];
    final usage = ref.watch(cacheUsageProvider);
    final downloads = ref.watch(downloadsUsageProvider).value;
    final localBreakdown = ref.watch(localStorageBreakdownProvider).value;
    final localUsage = ref.watch(localStorageUsageProvider).value;
    final localSubtitle = localBreakdown != null
        ? (localBreakdown.externalBooksCount > 0
              ? l10n.storageSettingsLocalSummary(
                  formatStorageBytes(localBreakdown.internalTotalBytes),
                  localBreakdown.externalBooksCount,
                )
              : l10n.storageSettingsLocalDeviceOnly(
                  localBreakdown.managedBooksCount,
                  formatStorageBytes(localBreakdown.internalTotalBytes),
                ))
        : (localUsage == null
              ? '—'
              : l10n.localComicsUsage(
                  localUsage.entries,
                  localUsage.humanSize,
                ));
    final cacheUsage = usage.value;
    // 不用 AsyncValue.when：Riverpod 3 首次失败是 AsyncLoading + hasError，
    // 按值/错误位判断才不会把"算不出来"显示成永久 loading。
    final cacheSubtitle = cacheUsage != null
        ? (cacheUsage.isEmpty
              ? l10n.nothingCachedYet
              : l10n.cachedItems(cacheUsage.humanSize, cacheUsage.entries))
        : (usage.hasError ? l10n.unavailable : l10n.calculating);

    return Scaffold(
      body: GlassPageBackground(
        child: SafeArea(
          bottom: false,
          child: CustomScrollView(
            slivers: <Widget>[
              // 设置页没有标题栏：第一组的分组说明就是最上面的内容。
              SliverPadding(
                padding: const EdgeInsets.only(bottom: AppSpacing.sm),
                sliver: SliverList.list(
                  children: <Widget>[
                    AppListGroup(
                      header: l10n.appearance,
                      children: <Widget>[
                        ListTile(
                          title: Text(l10n.theme),
                          subtitle: Padding(
                            padding: const EdgeInsets.only(top: AppSpacing.sm),
                            child: GlassSegmentedControl<ThemeMode>(
                              segments: <GlassSegment<ThemeMode>>[
                                GlassSegment<ThemeMode>(
                                  value: ThemeMode.system,
                                  label: l10n.themeSystem,
                                ),
                                GlassSegment<ThemeMode>(
                                  value: ThemeMode.light,
                                  label: l10n.themeLight,
                                ),
                                GlassSegment<ThemeMode>(
                                  value: ThemeMode.dark,
                                  label: l10n.themeDark,
                                ),
                              ],
                              selected: settings.themeMode,
                              onSelected: controller.setThemeMode,
                            ),
                          ),
                        ),
                        ListTile(
                          key: const Key('settings-language'),
                          title: Text(l10n.language),
                          subtitle: Padding(
                            padding: const EdgeInsets.only(top: AppSpacing.sm),
                            child: GlassSegmentedControl<AppLanguage>(
                              segments: <GlassSegment<AppLanguage>>[
                                GlassSegment<AppLanguage>(
                                  value: AppLanguage.system,
                                  label: l10n.languageSystem,
                                ),
                                GlassSegment<AppLanguage>(
                                  value: AppLanguage.en,
                                  label: l10n.languageEnglish,
                                ),
                                GlassSegment<AppLanguage>(
                                  value: AppLanguage.zh,
                                  label: l10n.languageChinese,
                                ),
                              ],
                              selected: settings.language,
                              onSelected: controller.setLanguage,
                            ),
                          ),
                        ),
                        SwitchListTile(
                          value: settings.forceEink,
                          onChanged: controller.setForceEink,
                          title: Text(l10n.einkMode),
                          subtitle: Text(l10n.einkModeHint),
                        ),
                        SwitchListTile(
                          key: const Key('settings-haptics'),
                          value: settings.haptics,
                          onChanged: controller.setHaptics,
                          title: Text(l10n.haptics),
                          subtitle: Text(l10n.hapticsHint),
                        ),
                      ],
                    ),
                    const SettingsReadingSection(),
                    const SettingsLibrarySection(),
                    AppListGroup(
                      header: l10n.history,
                      children: <Widget>[
                        ListTile(
                          key: const Key('settings-history'),
                          leading: const Icon(Icons.history),
                          title: Text(l10n.history),
                          onTap: () => context.push('/history'),
                        ),
                        ListTile(
                          key: const Key('settings-insights'),
                          leading: const Icon(Icons.insights_outlined),
                          title: Text(l10n.insights),
                          onTap: () => context.push('/insights'),
                        ),
                      ],
                    ),
                    AppListGroup(
                      header: l10n.cloudSyncHeader,
                      children: <Widget>[
                        if (servers.isEmpty)
                          ListTile(
                            leading: const Icon(Icons.cloud_outlined),
                            title: Text(l10n.noSavedServers),
                            subtitle: Text(l10n.cloudSyncSubtitle),
                          ),
                        for (final item in servers)
                          ListTile(
                            key: Key('server-${item.id}'),
                            leading: Icon(
                              item.id == current?.id
                                  ? Icons.check_circle
                                  : Icons.cloud_outlined,
                              color: item.id == current?.id
                                  ? Theme.of(context).colorScheme.primary
                                  : null,
                            ),
                            title: Text(item.label),
                            subtitle: Text(item.address.baseUrl),
                            trailing: IconButton(
                              key: Key('server-remove-${item.id}'),
                              tooltip: l10n.removeServerTooltip,
                              icon: const Icon(Icons.delete_outline),
                              onPressed: () =>
                                  _removeServer(context, ref, item),
                            ),
                            onTap: item.id == current?.id
                                ? null
                                : () => ref
                                      .read(sessionProvider.notifier)
                                      .switchTo(item),
                          ),
                        ListTile(
                          key: const Key('server-add'),
                          leading: const Icon(Icons.add),
                          title: Text(l10n.addServer),
                          subtitle: Text(l10n.addServerHint),
                          onTap: () {
                            ref.read(sessionProvider.notifier).signOut();
                            GoRouter.maybeOf(context)?.push('/connect');
                          },
                        ),
                      ],
                    ),
                    AppListGroup(
                      header: l10n.storage,
                      children: <Widget>[
                        ListTile(
                          key: const Key('settings-local-comics'),
                          leading: const Icon(Icons.folder_zip_outlined),
                          title: Text(l10n.localLibraryCenterTitle),
                          subtitle: Text(localSubtitle),
                          onTap: () => context.push('/local-library'),
                        ),
                        ListTile(
                          title: Text(l10n.offlineContent),
                          subtitle: Text(cacheSubtitle),
                          leading: const Icon(Icons.sd_storage_outlined),
                          trailing: TextButton(
                            onPressed: cacheUsage == null || cacheUsage.isEmpty
                                ? null
                                : () => _clearCache(context, ref),
                            child: Text(l10n.clear),
                          ),
                        ),
                        ListTile(
                          key: const Key('settings-downloads'),
                          title: Text(l10n.downloadedBooks),
                          subtitle: Text(
                            downloads == null
                                ? '—'
                                : l10n.downloadedUsage(
                                    downloads.entries,
                                    downloads.humanSize,
                                  ),
                          ),
                          leading: const Icon(Icons.download_done_outlined),
                          onTap: () => context.push('/downloads'),
                        ),
                      ],
                    ),
                    const DownloadSettingsSection(),
                    const SettingsBackupSection(),
                    const SettingsAboutSection(),
                  ],
                ),
              ),
              // 悬浮导航条压在内容之上：最后一块要能让开它。
              const SliverToBoxAdapter(
                child: SizedBox(height: AppSizes.navBarClearance),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// 清空被动浏览缓存与远程非 Range 归档暂存区（不含已整本下载的书与页图）。
Future<void> _clearCache(BuildContext context, WidgetRef ref) async {
  final l10n = AppLocalizations.of(context);
  await ref.read(httpCacheProvider).clear();
  try {
    await ref.read(remoteStagingCacheProvider).clearAll();
  } on Exception {
    // 测试/无原生目录权限环境下安全跳过暂存目录清理。
  }
  ref.invalidate(cacheUsageProvider);
  ref.invalidate(localStorageBreakdownProvider);
  if (!context.mounted) return;
  ScaffoldMessenger.of(context)
      .showSnackBar(SnackBar(content: Text(l10n.offlineContentCleared)));
}

/// 删除一台已保存的服务器（需要确认：删掉就要重新输入地址和 Key）。
Future<void> _removeServer(
  BuildContext context,
  WidgetRef ref,
  StoredServer server,
) async {
  final confirmed = await showDialog<bool>(
    context: context,
    builder: (BuildContext context) {
      final l10n = AppLocalizations.of(context);
      return AlertDialog(
        title: Text(l10n.removeServerTitle),
        content: Text(l10n.removeServerBody(server.address.baseUrl)),
        actions: <Widget>[
          TextButton(
            onPressed: () => Navigator.of(context).pop(false),
            child: Text(l10n.cancel),
          ),
          FilledButton(
            onPressed: () => Navigator.of(context).pop(true),
            child: Text(l10n.remove),
          ),
        ],
      );
    },
  );
  if (!(confirmed ?? false)) return;

  await ref.read(sessionProvider.notifier).removeServer(server);
}
