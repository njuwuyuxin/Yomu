import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:share_plus/share_plus.dart';
import 'package:yomu/src/data/logging/app_logger.dart';
import 'package:yomu/src/data/logging/diagnostic_report_service.dart';
import 'package:yomu/src/data/logging/log_entry.dart';
import 'package:yomu/src/data/logging/rolling_file_log_sink.dart';

void main() {
  group('AppLogger & DiagnosticReportService', () {
    late Directory tempDir;

    setUp(() async {
      tempDir = await Directory.systemTemp.createTemp('yomu_report_test_');
    });

    tearDown(() async {
      if (tempDir.existsSync()) {
        await tempDir.delete(recursive: true);
      }
    });

    test('installGlobalHooks 捕获 debugPrint 与 FlutterError 并正确还原', () async {
      final sink = RollingFileLogSink(directoryProvider: () async => tempDir);
      final fixedTime = DateTime.utc(2026, 12, 1, 8, 30, 0);
      final logger = AppLogger(sink: sink, clock: () => fixedTime);

      final beforeDebugPrint = debugPrint;
      final beforeFlutterError = FlutterError.onError;

      logger.installGlobalHooks(forwardToOriginalConsole: false);
      try {
        debugPrint('DownloadService: request failed with HTTP 502');
        debugPrint('CacheService: cleanup skipped');
        FlutterError.onError?.call(
          FlutterErrorDetails(
            exception: StateError('bad state on https://my.nas.lan:25600/x'),
            stack: StackTrace.fromString('#0 foo (package:yomu/foo.dart:12)'),
          ),
        );
      } finally {
        logger.uninstallGlobalHooks();
      }

      expect(identical(debugPrint, beforeDebugPrint), isTrue);
      expect(identical(FlutterError.onError, beforeFlutterError), isTrue);

      await logger.flush();
      final entries = logger.recentEntries;
      expect(
        entries.any(
          (AppLogEntry e) =>
              e.level == AppLogLevel.error && e.message.contains('HTTP 502'),
        ),
        isTrue,
      );
      expect(
        entries.any(
          (AppLogEntry e) =>
              e.level == AppLogLevel.warning &&
              e.message.contains('cleanup skipped'),
        ),
        isTrue,
      );
      final flutterErr = entries.firstWhere(
        (AppLogEntry e) => e.tag == 'FlutterError',
      );
      expect(flutterErr.level, AppLogLevel.error);
      expect(flutterErr.message, isNot(contains('my.nas.lan')));
      expect(flutterErr.stackTrace, contains('package:yomu/foo.dart:12'));
    });

    test('buildBundle 与 shareBundle 写出脱敏 .txt 附件并调用分享回调', () async {
      final sink = RollingFileLogSink(directoryProvider: () async => tempDir);
      final fixedNow = DateTime.utc(2026, 12, 1, 9, 5, 6);
      final logger = AppLogger(sink: sink, clock: () => fixedNow);
      logger.info('Sync', 'Synced custom.internal.server successfully');
      logger.error(
        'Reader',
        'Failed to load page',
        error: 'HttpException 500 on custom.internal.server',
      );

      String? sharedPath;
      String? sharedFileName;
      String? sharedSubject;
      String? sharedText;
      final service = DiagnosticReportService(
        logger: logger,
        tempDirProvider: () async => tempDir,
        clock: () => fixedNow,
        supportEmail: 'support@example.org',
        shareHandler:
            ({
              required String filePath,
              required String fileName,
              required String subject,
              required String text,
            }) async {
              sharedPath = filePath;
              sharedFileName = fileName;
              sharedSubject = subject;
              sharedText = text;
              return const ShareResult('mailto', ShareResultStatus.success);
            },
      );

      final metadata = DiagnosticMetadata(
        appVersion: '0.2.5',
        buildNumber: '7',
        operatingSystem: 'android',
        operatingSystemVersion: '15',
        einkActive: false,
        einkVendor: 'none',
        themeMode: 'system',
        localeTag: 'zh',
        exportedAt: fixedNow,
        savedServerCount: 1,
      );

      final result = await service.shareBundle(
        metadata: metadata,
        shareSubject: 'Yomu Logs',
        shareBody: 'Attached log file.',
        extraSecrets: const <String>['custom.internal.server'],
      );

      expect(result.status, ShareResultStatus.success);
      expect(sharedFileName, 'yomu-diagnostics-20261201-090506.txt');
      expect(sharedSubject, 'Yomu Logs');
      expect(sharedText, 'Attached log file.');
      expect(sharedPath, isNotNull);

      final file = File(sharedPath!);
      expect(file.existsSync(), isTrue);
      final content = await file.readAsString();
      expect(content, contains('=== Yomu Diagnostic Report ==='));
      expect(content, contains('App Version: 0.2.5 (7)'));
      expect(content, contains('Saved Komga Servers: 1'));
      expect(content, isNot(contains('custom.internal.server')));
      expect(content, contains('<redacted-host>'));
      expect(content, contains('Failed to load page'));
    });

    test('无任何日志时 buildBundle 生成明确的空日志占位说明', () async {
      final logger = AppLogger(sink: RollingFileLogSink());
      final fixedNow = DateTime.utc(2026, 12, 1, 0, 0, 0);
      final service = DiagnosticReportService(
        logger: logger,
        tempDirProvider: () async => tempDir,
        clock: () => fixedNow,
      );

      final bundle = await service.buildBundle(
        metadata: DiagnosticMetadata(
          appVersion: '0.2.5',
          buildNumber: '',
          operatingSystem: 'ios',
          operatingSystemVersion: '18.1',
          einkActive: false,
          einkVendor: 'none',
          themeMode: 'dark',
          localeTag: 'en',
          exportedAt: fixedNow,
          savedServerCount: 0,
        ),
      );

      expect(bundle.content, contains('(no log entries recorded)'));
      expect(bundle.sizeBytes, greaterThan(0));
      expect(bundle.lineCount, greaterThan(5));
    });

    test('AppLogger.error 自动对 FileSystemException 执行结构化路径脱敏', () async {
      final sink = RollingFileLogSink(directoryProvider: () async => tempDir);
      final fixedNow = DateTime.utc(2026, 12, 2, 12, 0, 0);
      final logger = AppLogger(sink: sink, clock: () => fixedNow);

      logger.error(
        'LocalReader',
        'open book failed',
        error: const FileSystemException(
          'No such file',
          '/data/user/0/app/PrivateFolder/MySecretComic.cbz',
          OSError('ENOENT', 2),
        ),
      );
      await logger.flush();

      final rawLogs = await logger.readCombinedLogs();
      expect(rawLogs, contains('LocalReader'));
      expect(rawLogs, contains('osError=2'));
      expect(rawLogs, contains('path=<path:.cbz#'));
      expect(rawLogs, isNot(contains('PrivateFolder')));
      expect(rawLogs, isNot(contains('MySecretComic')));
    });
  });
}
