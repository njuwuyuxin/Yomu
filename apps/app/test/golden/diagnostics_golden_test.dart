import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:yomu/src/data/logging/log_entry.dart';
import 'package:yomu/src/providers/diagnostics_provider.dart';
import 'package:yomu/src/screens/diagnostics_screen.dart';
import 'package:yomu_design_system/yomu_design_system.dart';

import 'golden_harness.dart';

/// 诊断日志页三套主题/形态基线矩阵（手机浅色 / 平板深色 / 墨水屏）。
///
/// 全部数据通过固定时间戳的控制器覆盖注入，严禁读取系统时钟或本机磁盘日志。
void main() {
  setUpAll(loadAppFonts);

  Future<void> pumpDiagnosticsGolden(
    WidgetTester tester, {
    required String name,
    required Size size,
    required ThemeData theme,
  }) async {
    await pumpGoldenScreen(
      tester,
      screen: const DiagnosticsScreen(),
      size: size,
      theme: theme,
      overrides: <Override>[
        diagnosticsControllerProvider.overrideWith(
          _GoldenDiagnosticsController.new,
        ),
      ],
    );
    await expectGolden(tester, name);
  }

  testWidgets('diagnostics@phone_light', (WidgetTester tester) async {
    await pumpDiagnosticsGolden(
      tester,
      name: 'diagnostics@phone_light',
      size: GoldenSizes.phone,
      theme: AppTheme.light(),
    );
  });

  testWidgets('diagnostics@tablet_dark', (WidgetTester tester) async {
    await pumpDiagnosticsGolden(
      tester,
      name: 'diagnostics@tablet_dark',
      size: GoldenSizes.tablet,
      theme: AppTheme.dark(),
    );
  });

  testWidgets('diagnostics@eink', (WidgetTester tester) async {
    await pumpDiagnosticsGolden(
      tester,
      name: 'diagnostics@eink',
      size: GoldenSizes.eink,
      theme: AppTheme.eink(),
    );
  });
}

class _GoldenDiagnosticsController extends DiagnosticsController {
  @override
  DiagnosticsState build() => DiagnosticsState(
    isLoading: false,
    storage: const LogStorageSummary(
      fileCount: 2,
      totalBytes: 42800,
      recentEntryCount: 3,
    ),
    entries: <AppLogEntry>[
      AppLogEntry(
        timestamp: DateTime.utc(2026, 12, 1, 9, 10, 12),
        level: AppLogLevel.info,
        tag: 'Lifecycle',
        message: 'App logger initialized',
      ),
      AppLogEntry(
        timestamp: DateTime.utc(2026, 12, 1, 9, 12, 45),
        level: AppLogLevel.warning,
        tag: 'Sync',
        message: 'Retry scheduled after timeout on https://<redacted-host>/api',
      ),
      AppLogEntry(
        timestamp: DateTime.utc(2026, 12, 1, 9, 14, 3),
        level: AppLogLevel.error,
        tag: 'Reader',
        message: 'Failed to decode page image #12',
        error: 'ImageCodecException: invalid PNG header',
      ),
    ],
  );
}
