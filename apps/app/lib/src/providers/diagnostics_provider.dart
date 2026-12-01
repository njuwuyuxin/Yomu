import 'dart:async';
import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:share_plus/share_plus.dart';
import 'package:yomu/src/data/logging/app_logger.dart';
import 'package:yomu/src/data/logging/diagnostic_report_service.dart';
import 'package:yomu/src/data/logging/log_entry.dart';
import 'package:yomu/src/data/logging/log_sanitizer.dart';
import 'package:yomu/src/providers/app_info_provider.dart';
import 'package:yomu/src/providers/settings_provider.dart';
import 'package:yomu/src/session/server_store.dart';
import 'package:yomu/src/session/session_controller.dart';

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

  Future<ShareResult> shareLogs({
    required String localeTag,
    required String shareSubject,
    required String shareBody,
  }) async {
    state = state.copyWith(isBusy: true);
    try {
      final metadata = _collectMetadata(localeTag: localeTag);
      final secrets = _collectDynamicSecrets();
      return await _service.shareBundle(
        metadata: metadata,
        shareSubject: shareSubject,
        shareBody: shareBody,
        extraSecrets: secrets,
      );
    } finally {
      if (ref.mounted) {
        state = state.copyWith(isBusy: false);
      }
    }
  }

  Future<void> clearLogs() async {
    state = state.copyWith(isBusy: true);
    try {
      await _logger.clear();
      await refresh();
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

  List<String> _collectDynamicSecrets() {
    final servers =
        ref.read(serverListProvider).value ?? const <StoredServer>[];
    final secrets = <String>[];
    for (final server in servers) {
      final base = server.address.baseUrl.trim();
      if (base.isNotEmpty) secrets.add(base);
      final parsed = Uri.tryParse(base);
      if (parsed != null && parsed.host.isNotEmpty) {
        secrets.add(parsed.host);
      }
    }
    return secrets;
  }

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
