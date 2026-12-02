import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';
import 'package:yomu/l10n/app_localizations.dart';
import 'package:yomu/l10n/l10n.dart';
import 'package:yomu/src/data/cache/http_cache_tables.dart';
import 'package:yomu/src/providers/local_import_provider.dart';
import 'package:yomu/src/providers/local_library_center_provider.dart';
import 'package:yomu/src/providers/local_scan_log_provider.dart';
import 'package:yomu/src/providers/local_storage_provider.dart';
import 'package:yomu/src/screens/local_library_center_screen.dart';
import 'package:yomu/src/screens/local_scan_detail_screen.dart';
import 'package:yomu_design_system/yomu_design_system.dart';

import 'support/scan_log_fakes.dart';

Future<void> _pumpDetail(
  WidgetTester tester, {
  LocalScanLogState? state,
}) async {
  await tester.pumpWidget(
    ProviderScope(
      overrides: <Override>[
        localScanLogProvider.overrideWith(
          () => FixedScanLogController(state ?? sampleScanLogState()),
        ),
      ],
      child: MaterialApp(
        locale: const Locale('en'),
        localizationsDelegates: appLocalizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        theme: AppTheme.light(),
        home: const LocalScanDetailScreen(),
      ),
    ),
  );
  await tester.pumpAndSettle();
}

void main() {
  testWidgets('扫描详情展示全部明细，并可按已导入 / 失败筛选', (WidgetTester tester) async {
    tester.view.physicalSize = const Size(390 * 2, 844 * 2);
    tester.view.devicePixelRatio = 2;
    addTearDown(tester.view.reset);

    await _pumpDetail(tester);

    expect(find.byKey(const Key('scan-detail-summary')), findsOneWidget);
    expect(find.text('Vol.1.cbz'), findsOneWidget);
    expect(find.text('Deleted Volume'), findsOneWidget);
    expect(find.text('Failed'), findsWidgets);

    await tester.tap(find.byKey(const Key('scan-detail-filter-failed')));
    await tester.pumpAndSettle();
    expect(find.text('Vol.4.cbz'), findsOneWidget);
    expect(find.text('Old Volume.cbz'), findsOneWidget);
    expect(find.text('Vol.1.cbz'), findsNothing);
    expect(find.textContaining('password-protected'), findsOneWidget);
    expect(find.textContaining('Access to the folder'), findsOneWidget);

    await tester.tap(find.byKey(const Key('scan-detail-filter-imported')));
    await tester.pumpAndSettle();
    expect(find.text('Vol.1.cbz'), findsOneWidget);
    expect(find.text('Vol.2.cbz'), findsOneWidget);
    expect(find.text('Side Story'), findsOneWidget);
    expect(find.text('Vol.3.cbz'), findsNothing);
    expect(find.text('Deleted Volume'), findsNothing);
  });

  testWidgets('还没有扫描记录时展示空状态', (WidgetTester tester) async {
    await _pumpDetail(tester, state: const LocalScanLogState());

    expect(find.textContaining('No scan yet'), findsOneWidget);
    expect(find.byKey(const Key('scan-detail-summary')), findsNothing);
  });

  testWidgets('扫描进度横幅的详细信息入口能进入扫描详情', (WidgetTester tester) async {
    tester.view.physicalSize = const Size(390 * 2, 844 * 2);
    tester.view.devicePixelRatio = 2;
    addTearDown(tester.view.reset);

    final router = GoRouter(
      initialLocation: '/local-library',
      routes: <RouteBase>[
        GoRoute(
          path: '/local-library',
          builder: (BuildContext context, GoRouterState state) =>
              const LocalLibraryCenterScreen(),
        ),
        GoRoute(
          path: '/local-library/scan-details',
          builder: (BuildContext context, GoRouterState state) =>
              const LocalScanDetailScreen(),
        ),
      ],
    );
    addTearDown(router.dispose);

    await tester.pumpWidget(
      ProviderScope(
        overrides: <Override>[
          mountedRootsProvider.overrideWithValue(
            const AsyncValue<List<MountedRootSummary>>.data(
              <MountedRootSummary>[],
            ),
          ),
          localStorageUsageProvider.overrideWithValue(
            const AsyncValue<CacheUsage>.data(CacheUsage(bytes: 0, entries: 0)),
          ),
          localStorageBreakdownProvider.overrideWithValue(
            const AsyncValue<LocalStorageBreakdown>.data(
              LocalStorageBreakdown.empty,
            ),
          ),
          localLibraryScanProvider.overrideWith(
            () => FixedLocalLibraryScanController(
              const LocalLibraryScanState(
                scanning: true,
                currentRootName: 'SD Card · Comics',
                scanned: 1,
                total: 2,
              ),
            ),
          ),
          localScanLogProvider.overrideWith(
            () => FixedScanLogController(sampleScanLogState()),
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

    expect(find.byKey(const Key('local-center-scan-details')), findsOneWidget);
    await tester.tap(find.byKey(const Key('local-center-scan-details')));
    await tester.pumpAndSettle();

    expect(find.byKey(const Key('scan-detail-summary')), findsOneWidget);
    expect(find.text('Scan details'), findsOneWidget);
  });
}
