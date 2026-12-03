import 'dart:async';
import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:share_plus/share_plus.dart';
import 'package:yomu/src/data/action_result.dart';
import 'package:yomu/src/data/local/mounted_root_summary.dart';
import 'package:yomu/src/data/logging/app_logger.dart';
import 'package:yomu/src/data/logging/diagnostic_report_service.dart';
import 'package:yomu/src/data/logging/log_entry.dart';
import 'package:yomu/src/data/logging/log_sanitizer.dart';
import 'package:yomu/src/data/remote_mount/remote_mount_config.dart';
import 'package:yomu/src/data/shelf_failure.dart';
import 'package:yomu/src/providers/app_info_provider.dart';
import 'package:yomu/src/providers/clipboard_provider.dart';
import 'package:yomu/src/providers/local_library_scan_controller.dart';
import 'package:yomu/src/providers/settings_provider.dart';
import 'package:yomu/src/session/server_store.dart';
import 'package:yomu/src/session/session_controller.dart';
import 'package:yomu_platform/yomu_platform.dart';

/// 诊断日志预览过滤档位。
enum DiagnosticLogFilter { all, warningsAndErrors }

/// 诊断日志页的只读状态快照。
class DiagnosticsState {
  const DiagnosticsState({
    this.isLoading = true,
    this.isBusy = false,
    this.storage = LogStorageSummary.empty,
    this.entries = const <AppLogEntry>[],
    this.filter = DiagnosticLogFilter.all,
    this.supportEmail = '',
  });

  final bool isLoading;
  final bool isBusy;
  final LogStorageSummary storage;
  final List<AppLogEntry> entries;
  final DiagnosticLogFilter filter;
  final String supportEmail;

  List<AppLogEntry> get visibleEntries {
    final filtered = switch (filter) {
      DiagnosticLogFilter.all => entries,
      DiagnosticLogFilter.warningsAndErrors =>
        entries.where((AppLogEntry e) => e.level.isWarningOrAbove).toList(),
    };
    return filtered.reversed.toList(growable: false);
  }

  DiagnosticsState copyWith({
    bool? isLoading,
    bool? isBusy,
    LogStorageSummary? storage,
    List<AppLogEntry>? entries,
    DiagnosticLogFilter? filter,
    String? supportEmail,
  }) => DiagnosticsState(
    isLoading: isLoading ?? this.isLoading,
    isBusy: isBusy ?? this.isBusy,
    storage: storage ?? this.storage,
    entries: entries ?? this.entries,
    filter: filter ?? this.filter,
    supportEmail: supportEmail ?? this.supportEmail,
  );
}

/// 全局日志器 Provider（测试环境可覆盖为纯内存实例）。
final Provider<AppLogger> appLoggerProvider = Provider<AppLogger>(
  (Ref ref) => AppLogger.instance,
);

/// 汇总当前已保存服务器与外部挂载根的敏感主机名/URL/目录标签，供落盘与导出双层脱敏复用。
List<String> collectRuntimeLogSecrets({
  required Iterable<StoredServer> servers,
  required Iterable<MountedRootSummary> roots,
}) {
  final secrets = <String>[];
  void addHostSecret(String rawUrl) {
    final trimmed = rawUrl.trim();
    if (trimmed.isEmpty) return;
    secrets.add(trimmed);
    final parsed = Uri.tryParse(trimmed);
    if (parsed != null && parsed.host.isNotEmpty) {
      secrets.add(parsed.host);
    }
  }

  for (final server in servers) {
    addHostSecret(server.address.baseUrl);
  }
  for (final root in roots) {
    final name = root.displayName.trim();
    if (name.length >= 3) secrets.add(name);
    final uri = root.uriOrBookmark.trim();
    if (uri.isNotEmpty) secrets.add(uri);
    if (root.kind == ExternalRootKind.webdav) {
      final cfg = WebDavMountConfig.tryParse(root.configJson, fallbackUri: uri);
      if (cfg != null) {
        addHostSecret(cfg.primaryUrl);
        if (cfg.fallbackUrl != null) {
          addHostSecret(cfg.fallbackUrl!);
        }
      }
    } else if (root.kind == ExternalRootKind.smb) {
      final cfg = SmbMountConfig.tryParse(root.configJson, fallbackUri: uri);
      if (cfg != null) {
        if (cfg.host.isNotEmpty) secrets.add(cfg.host);
        if (cfg.fallbackHost != null && cfg.fallbackHost!.isNotEmpty) {
          secrets.add(cfg.fallbackHost!);
        }
        if (cfg.shareName.length >= 3) secrets.add(cfg.shareName);
      }
    }
  }
  return secrets;
}

/// 将已保存服务器与挂载根敏感词持续同步到 [AppLogger]，确保日志落盘前即擦除明文主机名与挂载名。
final Provider<void> logSecretsSyncProvider = Provider<void>((Ref ref) {
  final logger = ref.watch(appLoggerProvider);
  void sync() {
    final servers =
        ref.read(serverListProvider).value ?? const <StoredServer>[];
    final roots =
        ref.read(mountedRootsProvider).value ?? const <MountedRootSummary>[];
    logger.updateRuntimeSecrets(
      collectRuntimeLogSecrets(servers: servers, roots: roots),
    );
  }

  ref.listen<AsyncValue<List<StoredServer>>>(
    serverListProvider,
    (_, _) => sync(),
    fireImmediately: true,
  );
  ref.listen<AsyncValue<List<MountedRootSummary>>>(
    mountedRootsProvider,
    (_, _) => sync(),
    fireImmediately: true,
  );
});

/// 诊断报告组装与分享服务 Provider。
final Provider<DiagnosticReportService> diagnosticReportServiceProvider =
    Provider<DiagnosticReportService>(
      (Ref ref) =>
          DiagnosticReportService(logger: ref.watch(appLoggerProvider)),
    );

/// 诊断日志页控制器：管理日志概览刷新、预览过滤、打包分享与清空。
final NotifierProvider<DiagnosticsController, DiagnosticsState>
diagnosticsControllerProvider =
    NotifierProvider<DiagnosticsController, DiagnosticsState>(
      DiagnosticsController.new,
    );

class DiagnosticsController extends Notifier<DiagnosticsState> {
  @override
  DiagnosticsState build() {
    final service = ref.watch(diagnosticReportServiceProvider);
    unawaited(refresh());
    return DiagnosticsState(supportEmail: service.supportEmail);
  }

  AppLogger get _logger => ref.read(appLoggerProvider);
  DiagnosticReportService get _service =>
      ref.read(diagnosticReportServiceProvider);

  void setFilter(DiagnosticLogFilter filter) {
    if (state.filter == filter) return;
    state = state.copyWith(filter: filter);
  }

  Future<void> refresh() async {
    final secrets = _collectDynamicSecrets();
    final storage = await _logger.inspectStorage();
    final sanitizedEntries = _logger.recentEntries
        .map((AppLogEntry entry) => _sanitizeEntry(entry, secrets))
        .toList(growable: false);
    if (!ref.mounted) return;
    state = state.copyWith(
      isLoading: false,
      storage: storage,
      entries: sanitizedEntries,
      supportEmail: _service.supportEmail,
    );
  }

  Future<DiagnosticLogBundle> buildExportBundle({
    required String localeTag,
  }) async {
    final metadata = _collectMetadata(localeTag: localeTag);
    final secrets = _collectDynamicSecrets();
    return _service.buildBundle(metadata: metadata, extraSecrets: secrets);
  }

  Future<ActionResult<ShareResult>> shareLogs({
    required String localeTag,
    required String shareSubject,
    required String shareBody,
  }) async {
    state = state.copyWith(isBusy: true);
    try {
      return await guardAction<ShareResult>(() async {
        final metadata = _collectMetadata(localeTag: localeTag);
        final secrets = _collectDynamicSecrets();
        return _service.shareBundle(
          metadata: metadata,
          shareSubject: shareSubject,
          shareBody: shareBody,
          extraSecrets: secrets,
        );
      }, tag: 'DiagnosticsController.shareLogs');
    } finally {
      if (ref.mounted) {
        state = state.copyWith(isBusy: false);
      }
    }
  }

  /// 生成脱敏诊断日志并写入系统剪贴板（统一收口读日志与剪贴板异常）。
  Future<ActionResult<void>> copyLogs({required String localeTag}) {
    return guardAction<void>(() async {
      final bundle = await buildExportBundle(localeTag: localeTag);
      try {
        await ref.read(appClipboardProvider).writeText(bundle.content);
      } on Exception catch (error, stack) {
        _logger.error(
          'DiagnosticsController',
          'copyLogs clipboard failed',
          error: error,
          stackTrace: stack,
        );
        throw const ClipboardFailure();
      }
    }, tag: 'DiagnosticsController.copyLogs');
  }

  Future<ActionResult<void>> clearLogs() async {
    state = state.copyWith(isBusy: true);
    try {
      return await guardAction<void>(() async {
        await _logger.clear();
        await refresh();
      }, tag: 'DiagnosticsController.clearLogs');
    } finally {
      if (ref.mounted) {
        state = state.copyWith(isBusy: false);
      }
    }
  }

  DiagnosticMetadata _collectMetadata({required String localeTag}) {
    final appInfo = ref.read(appInfoProvider).value;
    final settings = ref.read(settingsProvider);
    final einkActive = ref.read(effectiveEinkProvider);
    final servers =
        ref.read(serverListProvider).value ?? const <StoredServer>[];

    return DiagnosticMetadata(
      appVersion: appInfo?.version ?? kFallbackAppVersion,
      buildNumber: appInfo?.buildNumber ?? '',
      operatingSystem: Platform.operatingSystem,
      operatingSystemVersion: Platform.operatingSystemVersion,
      einkActive: einkActive,
      einkVendor: einkActive
          ? (settings.forceEink ? 'forced' : 'detected')
          : 'none',
      themeMode: settings.themeMode.name,
      localeTag: localeTag,
      exportedAt: _service.now(),
      savedServerCount: servers.length,
    );
  }

  List<String> _collectDynamicSecrets() => collectRuntimeLogSecrets(
    servers: ref.read(serverListProvider).value ?? const <StoredServer>[],
    roots: ref.read(mountedRootsProvider).value ?? const <MountedRootSummary>[],
  );

  AppLogEntry _sanitizeEntry(AppLogEntry entry, List<String> secrets) {
    if (secrets.isEmpty) return entry;
    return AppLogEntry(
      timestamp: entry.timestamp,
      level: entry.level,
      tag: entry.tag,
      message: LogSanitizer.sanitize(entry.message, extraSecrets: secrets),
      error: entry.error == null
          ? null
          : LogSanitizer.sanitize(entry.error!, extraSecrets: secrets),
      stackTrace: entry.stackTrace == null
          ? null
          : LogSanitizer.sanitize(entry.stackTrace!, extraSecrets: secrets),
    );
  }
}
