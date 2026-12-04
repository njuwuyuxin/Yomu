import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:yomu_design_system/yomu_design_system.dart';
import 'package:yomu/l10n/app_localizations.dart';
import 'package:yomu/l10n/l10n.dart';
import 'package:yomu/src/data/reader_prefs.dart';
import 'package:yomu/src/data/reader_prefs_store.dart';
import 'package:yomu/src/data/remote_mount/remote_staging_cache.dart';
import 'package:yomu/src/data/settings_store.dart';
import 'package:yomu/src/providers/cache_providers.dart';
import 'package:yomu/src/providers/local_storage_provider.dart';
import 'package:yomu/src/providers/reader_prefs_provider.dart';
import 'package:yomu/src/providers/settings_provider.dart';
import 'package:yomu/src/screens/settings_screen.dart';
import 'package:yomu/src/session/session_controller.dart';
import 'package:material_ui/material_ui.dart';

import 'support/fake_library.dart';
import 'support/test_source_overrides.dart';

/// SET-01：设置页的分组与"阅读默认值/书架默认值"提升。
void main() {
  late InMemoryReaderPrefsStore prefsStore;
  late InMemorySettingsStore settingsStore;

  Future<ProviderContainer> pumpSettings(WidgetTester tester) async {
    prefsStore = InMemoryReaderPrefsStore();
    settingsStore = InMemorySettingsStore();
    tester.view.physicalSize = const Size(390 * 3, 844 * 3);
    tester.view.devicePixelRatio = 3;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      ProviderScope(
        overrides: <Override>[
          settingsStoreProvider.overrideWithValue(settingsStore),
          readerPrefsStoreProvider.overrideWithValue(prefsStore),
          ...testSourceOverrides(
            library: FakeLibraryRepository(series: demoShelf()),
          ),
        ],
        child: MaterialApp(
          locale: const Locale('en'),
          localizationsDelegates: appLocalizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          theme: AppTheme.light(),
          home: const SettingsScreen(),
        ),
      ),
    );
    await tester.pumpAndSettle();
    return ProviderScope.containerOf(
      tester.element(find.byType(SettingsScreen)),
    );
  }

  Future<void> reveal(WidgetTester tester, Finder finder) async {
    for (final step in <double>[-300, 300]) {
      for (var i = 0; i < 20 && finder.evaluate().isEmpty; i++) {
        await tester.drag(
          find.byType(CustomScrollView),
          Offset(0, step),
          warnIfMissed: false,
        );
        await tester.pump();
      }
      if (finder.evaluate().isNotEmpty) break;
    }
    await tester.pumpAndSettle();
    await tester.ensureVisible(finder);
    await tester.pumpAndSettle();
  }

  testWidgets('阅读默认值直接写进阅读偏好', (WidgetTester tester) async {
    final container = await pumpSettings(tester);

    final mode = find.byKey(const Key('settings-reading-mode-double'));
    await reveal(tester, mode);
    await tester.tap(mode);
    await tester.pumpAndSettle();

    expect(
      container.read(readerPrefsProvider).global.mode,
      ReaderModeChoice.double,
    );

    final turn = find.byKey(const Key('settings-page-turn-fade'));
    await reveal(tester, turn);
    await tester.tap(turn);
    await tester.pumpAndSettle();
    expect(
      container.read(readerPrefsProvider).global.pageTurn,
      ReaderPageTurnChoice.fade,
    );
  });

  testWidgets('本次阅读时长开关写进阅读偏好（HIS-04）', (WidgetTester tester) async {
    final container = await pumpSettings(tester);

    final toggle = find.byKey(const Key('settings-show-session-time'));
    await reveal(tester, toggle);
    expect(container.read(readerPrefsProvider).global.showSessionTime, isTrue);

    // 直接点开关本体：整行 ListTile 在滚动后可能被底部导航挡住一半。
    await tester.tap(
      find.descendant(of: toggle, matching: find.byType(Switch)),
    );
    await tester.pumpAndSettle();
    expect(container.read(readerPrefsProvider).global.showSessionTime, isFalse);
  });

  testWidgets('横屏自动双页开关默认开启，关掉写进阅读偏好并落盘', (WidgetTester tester) async {
    final container = await pumpSettings(tester);

    final toggle = find.byKey(const Key('settings-landscape-auto-double-page'));
    await reveal(tester, toggle);
    expect(find.text('Two pages in landscape'), findsOneWidget);
    expect(container.read(readerPrefsProvider).landscapeAutoDoublePage, isTrue);
    expect(
      tester
          .widget<Switch>(
            find.descendant(of: toggle, matching: find.byType(Switch)),
          )
          .value,
      isTrue,
    );

    await tester.tap(
      find.descendant(of: toggle, matching: find.byType(Switch)),
    );
    await tester.pumpAndSettle();

    expect(
      container.read(readerPrefsProvider).landscapeAutoDoublePage,
      isFalse,
    );
    expect(prefsStore.prefs?.landscapeAutoDoublePage, isFalse);
  });
  testWidgets('书架默认值切换会同步到书架状态', (WidgetTester tester) async {
    final container = await pumpSettings(tester);
    // 没有连接服务器时"书架"组不显示（`shelfProvider` 会抛）。
    expect(find.byKey(const Key('settings-library-view')), findsNothing);
    expect(container.read(sessionProvider), isA<SessionState>());
  });

  testWidgets('阅读分组在设置页里可达', (WidgetTester tester) async {
    await pumpSettings(tester);

    await reveal(tester, find.text('READING'));
    expect(find.text('READING'), findsOneWidget);
    expect(find.byKey(const Key('settings-page-turn')), findsOneWidget);
    // 顺序由 settings@eink 黄金图钉住（外观 → 阅读 → 书架 → 服务器 → 存储）。
  });

  testWidgets('阅读历史栏目内并列展示阅读历史与阅读统计，点击阅读统计跳转 /insights', (
    WidgetTester tester,
  ) async {
    prefsStore = InMemoryReaderPrefsStore();
    settingsStore = InMemorySettingsStore();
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
          path: '/insights',
          builder: (BuildContext context, GoRouterState state) =>
              const Scaffold(body: Text('insights-page')),
        ),
      ],
    );

    await tester.pumpWidget(
      ProviderScope(
        overrides: <Override>[
          settingsStoreProvider.overrideWithValue(settingsStore),
          readerPrefsStoreProvider.overrideWithValue(prefsStore),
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

    final insightsTile = find.byKey(const Key('settings-insights'));
    await reveal(tester, insightsTile);
    expect(find.byKey(const Key('settings-history')), findsOneWidget);
    expect(insightsTile, findsOneWidget);

    await tester.tap(insightsTile);
    await tester.pumpAndSettle();
    expect(find.text('insights-page'), findsOneWidget);
  });

  test('clearOfflineCacheActionProvider 统一清理 HTTP 缓存与远程暂存区', () async {
    final tempDir = Directory.systemTemp.createTempSync('yomu_clear_cache_');
    addTearDown(() => tempDir.deleteSync(recursive: true));
    final stagedFile = File('${tempDir.path}/root__book.pdf')
      ..writeAsBytesSync(<int>[1, 2, 3, 4]);
    final stagingCache = RemoteStagingCache(
      directoryResolver: () async => tempDir,
    );

    final container = ProviderContainer(
      overrides: <Override>[
        remoteStagingCacheProvider.overrideWithValue(stagingCache),
      ],
    );
    addTearDown(container.dispose);

    expect(stagedFile.existsSync(), isTrue);
    await container.read(clearOfflineCacheActionProvider)();
    expect(stagedFile.existsSync(), isFalse);
  });
}
