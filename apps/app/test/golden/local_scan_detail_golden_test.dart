import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:yomu/src/providers/local_scan_log_provider.dart';
import 'package:yomu/src/screens/local_scan_detail_screen.dart';
import 'package:yomu_design_system/yomu_design_system.dart';

import '../support/scan_log_fakes.dart';
import 'golden_harness.dart';

Future<void> _pump(
  WidgetTester tester, {
  required Size size,
  required ThemeData theme,
}) => pumpGoldenScreen(
  tester,
  screen: const LocalScanDetailScreen(),
  size: size,
  theme: theme,
  overrides: <Override>[
    localScanLogProvider.overrideWith(
      () => FixedScanLogController(sampleScanLogState()),
    ),
  ],
);

void main() {
  setUpAll(loadAppFonts);

  testWidgets('local_scan_detail@phone_light', (WidgetTester tester) async {
    await _pump(tester, size: GoldenSizes.phone, theme: AppTheme.light());
    await expectGolden(tester, 'local_scan_detail@phone_light');
  });

  testWidgets('local_scan_detail@tablet_dark', (WidgetTester tester) async {
    await _pump(tester, size: GoldenSizes.tablet, theme: AppTheme.dark());
    await expectGolden(tester, 'local_scan_detail@tablet_dark');
  });

  testWidgets('local_scan_detail@eink', (WidgetTester tester) async {
    await _pump(tester, size: GoldenSizes.eink, theme: AppTheme.eink());
    await expectGolden(tester, 'local_scan_detail@eink');
  });
}
