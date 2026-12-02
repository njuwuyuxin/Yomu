import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';
import 'package:share_plus/share_plus.dart';
import 'package:yomu/l10n/app_localizations.dart';
import 'package:yomu/l10n/l10n.dart';
import 'package:yomu/src/data/logging/app_logger.dart';
import 'package:yomu/src/data/logging/diagnostic_report_service.dart';
import 'package:yomu/src/data/logging/rolling_file_log_sink.dart';
import 'package:yomu/src/data/reader_prefs_store.dart';
import 'package:yomu/src/data/settings_store.dart';
import 'package:yomu/src/providers/app_info_provider.dart';
import 'package:yomu/src/providers/clipboard_provider.dart';
import 'package:yomu/src/providers/diagnostics_provider.dart';
import 'package:yomu/src/providers/reader_prefs_provider.dart';
import 'package:yomu/src/providers/settings_provider.dart';
import 'package:yomu/src/screens/diagnostics_screen.dart';
import 'package:yomu/src/screens/settings_screen.dart';
import 'package:yomu/src/session/server_store.dart';
import 'package:yomu/src/session/session_controller.dart';
import 'package:yomu_design_system/yomu_design_system.dart';

import '../support/fake_library.dart';
import '../support/test_source_overrides.dart';

void main() {
  testWidgets('诊断日志页支持筛选、复制、分享与二次确认清空', (WidgetTester tester) async {
    final fixedNow = DateTime.utc(2026, 12, 1, 12, 0, 0);
    // Widget 测试处于 FakeAsync zone，使用纯内存 sink + 内存 fileWriter 避免阻塞真磁盘 I/O；
    // 真实文件滚动落盘与临时文件导出由 rolling_file_log_sink_test 与 app_logger_and_report_test 覆盖。
    final logger = AppLogger(sink: RollingFileLogSink(), clock: () => fixedNow);
    logger.info('Sync', 'Completed sync batch');
    logger.warning('Cache', 'Evicted stale cache entry');
    logger.error('Reader', 'Failed decoding page 3', error: 'FormatException');

    String? writtenFileName;
    String? writtenContent;
    String? sharedFilePath;
    String? sharedSubject;
    final service = DiagnosticReportService(
      logger: logger,
      clock: () => fixedNow,
      supportEmail: 'help@yomu.example',
      fileWriter: (String fileName, String content) async {
        writtenFileName = fileName;
        writtenContent = content;
        return '/tmp/$fileName';
      },
      shareHandler:
          ({
            required String filePath,
            required String fileName,
            required String subject,
            required String text,
          }) async {
            sharedFilePath = filePath;
            sharedSubject = subject;
            return const ShareResult('mail', ShareResultStatus.success);
          },
    );

    String? clipboardText;
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      SystemChannels.platform,
      (MethodCall call) async {
        if (call.method == 'Clipboard.setData') {
          final args = call.arguments as Map<Object?, Object?>?;
          clipboardText = args?['text'] as String?;
        }
        return null;
      },
    );
    addTearDown(
      () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        null,
      ),
    );

    await tester.pumpWidget(
      ProviderScope(
        overrides: <Override>[
          appLoggerProvider.overrideWithValue(logger),
          diagnosticReportServiceProvider.overrideWithValue(service),
          appInfoProvider.overrideWith(
            (Ref ref) async =>
                const AppInfo(version: '0.2.5', buildNumber: '7'),
          ),
          serverStoreProvider.overrideWithValue(InMemoryServerStore()),
          settingsStoreProvider.overrideWithValue(InMemorySettingsStore()),
        ],
        child: MaterialApp(
          locale: const Locale('en'),
          localizationsDelegates: appLocalizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          theme: AppTheme.light(),
          home: const DiagnosticsScreen(),
        ),
      ),
    );
    await tester.pumpAndSettle();

    // 1. 初始显示全部 3 条日志（最新在前）与推荐邮箱提示。
    expect(find.textContaining('help@yomu.example'), findsOneWidget);
    expect(find.textContaining('Failed decoding page 3'), findsOneWidget);
    expect(find.textContaining('Completed sync batch'), findsOneWidget);

    // 2. 切换到"仅警告与错误"过滤掉 info 日志。
    await tester.tap(find.text('Warnings & errors'));
    await tester.pumpAndSettle();
    expect(find.textContaining('Failed decoding page 3'), findsOneWidget);
    expect(find.textContaining('Evicted stale cache entry'), findsOneWidget);
    expect(find.textContaining('Completed sync batch'), findsNothing);

    // 3. 点击复制：完整报告写入剪贴板。
    await tester.tap(find.byKey(const Key('diagnostics-copy')));
    await tester.pumpAndSettle();
    expect(clipboardText, contains('=== Yomu Diagnostic Report ==='));
    expect(clipboardText, contains('Failed decoding page 3'));

    // 4. 点击分享：写出脱敏日志并调用分享回调。
    await tester.tap(find.byKey(const Key('diagnostics-share')));
    await tester.pumpAndSettle();
    expect(sharedSubject, contains('0.2.5 (7)'));
    expect(writtenFileName, 'yomu-diagnostics-20261201-120000.txt');
    expect(sharedFilePath, '/tmp/yomu-diagnostics-20261201-120000.txt');
    expect(writtenContent, contains('Failed decoding page 3'));

    // 5. 清空日志需二次确认：先取消，再确认清空。
    await tester.tap(find.byKey(const Key('diagnostics-clear')));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('diagnostics-clear-confirm')), findsOneWidget);
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
    expect(logger.recentEntries, isNotEmpty);

    await tester.tap(find.byKey(const Key('diagnostics-clear')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('diagnostics-clear-ok')));
    await tester.pumpAndSettle();
    expect(logger.recentEntries, isEmpty);
    expect(find.byKey(const Key('diagnostics-preview-empty')), findsOneWidget);
  });

  testWidgets('设置页关于分组包含诊断日志入口并跳转至 /diagnostics', (WidgetTester tester) async {
    tester.view.physicalSize = const Size(390 * 3, 844 * 3);
    tester.view.devicePixelRatio = 3;
    addTearDown(tester.view.reset);

    final router = GoRouter(
      initialLocation: '/settings',
      routes: <RouteBase>[
        GoRoute(
          path: '/settings',
          builder: (BuildContext context, GoRouterState state) =>
              const SettingsScreen(),
        ),
        GoRoute(
          path: '/diagnostics',
          builder: (BuildContext context, GoRouterState state) =>
              const Scaffold(body: Text('diagnostics-page')),
        ),
      ],
    );

    await tester.pumpWidget(
      ProviderScope(
        overrides: <Override>[
          settingsStoreProvider.overrideWithValue(InMemorySettingsStore()),
          readerPrefsStoreProvider.overrideWithValue(
            InMemoryReaderPrefsStore(),
          ),
          serverStoreProvider.overrideWithValue(InMemoryServerStore()),
          ...testSourceOverrides(
            library: FakeLibraryRepository(series: demoShelf()),
          ),
        ],
        child: MaterialApp.router(
          locale: const Locale('en'),
          localizationsDelegates: appLocalizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          theme: AppTheme.light(),
          routerConfig: router,
        ),
      ),
    );
    await tester.pumpAndSettle();

    final tile = find.byKey(const Key('settings-diagnostics'));
    await tester.scrollUntilVisible(
      tile,
      300,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.pumpAndSettle();
    expect(tile, findsOneWidget);

    await tester.tap(tile);
    await tester.pumpAndSettle();
    expect(find.text('diagnostics-page'), findsOneWidget);
  });

  testWidgets('诊断日志页按真实原因提示磁盘满、分享失败与剪贴板失败', (WidgetTester tester) async {
    final fixedNow = DateTime.utc(2026, 12, 1, 12, 0, 0);
    final logger = AppLogger(sink: RollingFileLogSink(), clock: () => fixedNow);
    logger.info('Sync', 'Completed sync batch');

    var failMode = 'diskFull';
    final service = DiagnosticReportService(
      logger: logger,
      clock: () => fixedNow,
      fileWriter: (String fileName, String content) async {
        if (failMode == 'diskFull') {
          throw const FileSystemException(
            'Write failed',
            '/tmp/log.txt',
            OSError('No space left on device', 28),
          );
        }
        return '/tmp/$fileName';
      },
      shareHandler:
          ({
            required String filePath,
            required String fileName,
            required String subject,
            required String text,
          }) async {
            throw PlatformException(code: 'share_unavailable');
          },
    );

    await tester.pumpWidget(
      ProviderScope(
        overrides: <Override>[
          appLoggerProvider.overrideWithValue(logger),
          diagnosticReportServiceProvider.overrideWithValue(service),
          appClipboardProvider.overrideWithValue(_FailingClipboard()),
          appInfoProvider.overrideWith(
            (Ref ref) async =>
                const AppInfo(version: '0.2.6', buildNumber: '8'),
          ),
          serverStoreProvider.overrideWithValue(InMemoryServerStore()),
          settingsStoreProvider.overrideWithValue(InMemorySettingsStore()),
        ],
        child: MaterialApp(
          locale: const Locale('en'),
          localizationsDelegates: appLocalizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          theme: AppTheme.light(),
          home: const DiagnosticsScreen(),
        ),
      ),
    );
    await tester.pumpAndSettle();

    // 1. 导出写临时文件遇到磁盘满：明确提示 Storage is full。
    await tester.tap(find.byKey(const Key('diagnostics-share')));
    await tester.pumpAndSettle();
    expect(find.text('Storage is full'), findsOneWidget);
    expect(find.text('Failed to load'), findsNothing);

    // 2. 写文件成功但系统分享面板调起失败：明确提示分享失败。
    failMode = 'shareError';
    await tester.tap(find.byKey(const Key('diagnostics-share')));
    await tester.pumpAndSettle();
    expect(find.text("Couldn't open the share sheet"), findsOneWidget);

    // 3. 复制日志时剪贴板失败：明确提示剪贴板不可用。
    await tester.tap(find.byKey(const Key('diagnostics-copy')));
    await tester.pumpAndSettle();
    expect(find.text("Couldn't access the clipboard"), findsOneWidget);
  });
}

final class _FailingClipboard implements AppClipboard {
  @override
  Future<String?> readText() async =>
      throw PlatformException(code: 'clipboard_error');

  @override
  Future<void> writeText(String text) async =>
      throw PlatformException(code: 'clipboard_error');
}
