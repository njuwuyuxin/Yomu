/// 应用日志等级。
enum AppLogLevel {
  debug('D'),
  info('I'),
  warning('W'),
  error('E'),
  fatal('F');

  const AppLogLevel(this.shortTag);

  final String shortTag;

  bool get isWarningOrAbove =>
      this == AppLogLevel.warning ||
      this == AppLogLevel.error ||
      this == AppLogLevel.fatal;
}

/// 单条结构化运行日志。
class AppLogEntry {
  const AppLogEntry({
    required this.timestamp,
    required this.level,
    required this.tag,
    required this.message,
    this.error,
    this.stackTrace,
  });

  final DateTime timestamp;
  final AppLogLevel level;
  final String tag;
  final String message;
  final String? error;
  final String? stackTrace;

  /// 格式化为易于 grep / 排查的单条日志块（时间戳统一 UTC ISO-8601）。
  String formatLine() {
    final ts = timestamp.toUtc().toIso8601String();
    final buf = StringBuffer('$ts [${level.shortTag}] [$tag] $message');
    if (error != null && error!.isNotEmpty) {
      buf.write(' | error: $error');
    }
    if (stackTrace != null && stackTrace!.isNotEmpty) {
      final trimmed = stackTrace!.trimRight();
      for (final line in trimmed.split('\n')) {
        buf
          ..writeln()
          ..write('    $line');
      }
    }
    return buf.toString();
  }
}

/// 日志文件与内存缓冲占用汇总。
class LogStorageSummary {
  const LogStorageSummary({
    required this.fileCount,
    required this.totalBytes,
    required this.recentEntryCount,
  });

  static const LogStorageSummary empty = LogStorageSummary(
    fileCount: 0,
    totalBytes: 0,
    recentEntryCount: 0,
  );

  final int fileCount;
  final int totalBytes;
  final int recentEntryCount;

  bool get isEmpty => fileCount == 0 && recentEntryCount == 0;

  String get humanSize {
    if (totalBytes < 1024) return '$totalBytes B';
    final kb = totalBytes / 1024;
    if (kb < 1024) return '${kb.toStringAsFixed(1)} KB';
    final mb = kb / 1024;
    return '${mb.toStringAsFixed(2)} MB';
  }
}

/// 诊断报告头部环境元数据（不含任何个人隐私或服务器地址）。
class DiagnosticMetadata {
  const DiagnosticMetadata({
    required this.appVersion,
    required this.buildNumber,
    required this.operatingSystem,
    required this.operatingSystemVersion,
    required this.einkActive,
    required this.einkVendor,
    required this.themeMode,
    required this.localeTag,
    required this.exportedAt,
    required this.savedServerCount,
  });

  final String appVersion;
  final String buildNumber;
  final String operatingSystem;
  final String operatingSystemVersion;
  final bool einkActive;
  final String einkVendor;
  final String themeMode;
  final String localeTag;
  final DateTime exportedAt;
  final int savedServerCount;

  String formatHeader() {
    final versionLabel = buildNumber.isEmpty
        ? appVersion
        : '$appVersion ($buildNumber)';
    final lines = <String>[
      '=== Yomu Diagnostic Report ===',
      'Exported (UTC): ${exportedAt.toUtc().toIso8601String()}',
      'App Version: $versionLabel',
      'OS: $operatingSystem ($operatingSystemVersion)',
      'E-Ink Mode: ${einkActive ? 'on' : 'off'} (vendor: $einkVendor)',
      'Theme: $themeMode',
      'Locale: $localeTag',
      'Saved Komga Servers: $savedServerCount',
      '==============================',
    ];
    return lines.join('\n');
  }
}
