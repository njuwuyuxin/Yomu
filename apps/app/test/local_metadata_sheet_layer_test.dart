import 'dart:io';

import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';
import 'package:yomu/l10n/app_localizations.dart';
import 'package:yomu/l10n/l10n.dart';
import 'package:yomu/src/data/local/local_catalog_query_dao.dart';
import 'package:yomu/src/data/local/local_catalog_write_dao.dart';
import 'package:yomu/src/data/local/local_comics_storage.dart';
import 'package:yomu/src/data/local/local_catalog_database.dart';
import 'package:yomu/src/data/progress/progress_database.dart';
import 'package:yomu/src/data/settings_store.dart';
import 'package:yomu/src/providers/progress_providers.dart';
import 'package:yomu/src/providers/settings_provider.dart';
import 'package:yomu/src/providers/source_registry_provider.dart';
import 'package:yomu/src/screens/library_screen.dart';
import 'package:yomu/src/session/server_store.dart';
import 'package:yomu/src/session/session_controller.dart';
import 'package:yomu/src/widgets/adaptive_shell.dart';
import 'package:yomu/src/widgets/floating_nav_bar.dart';
import 'package:yomu_design_system/yomu_design_system.dart';
import 'package:yomu_local_archive/yomu_local_archive.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('书架页长按编辑信息面板层级', () {
    late Directory tempDir;
    late LocalCatalogDatabase db;

    setUp(() {
      tempDir = Directory.systemTemp.createTempSync('yomu_edit_layer_');
      db = LocalCatalogDatabase(NativeDatabase.memory());
    });

    tearDown(() async {
      await db.close();
      if (tempDir.existsSync()) tempDir.deleteSync(recursive: true);
    });

    testWidgets('从带底部 dock 栏的书架页长按进入编辑信息，编辑面板位于 dock 栏上方且确定按钮可直接点击保存', (
      WidgetTester tester,
    ) async {
      await db.insertImportedLocalBook(
        const LocalBookImportDraft(
          bookId: 'local:b_1',
          seriesIdOverride: 'local:s_1',
          seriesTitle: '原始标题',
          bookName: 'Vol.1',
          storageKind: 'zip',
          relativePath: 'b_1.cbz',
          sizeBytes: 100,
          pages: <ArchivePageEntry>[
            ArchivePageEntry(
              number: 1,
              entryName: '01.jpg',
              uncompressedSize: 100,
            ),
          ],
        ),
        generateSeriesId: () => 'local:s_1',
      );

      tester.view.physicalSize = const Size(390 * 3, 844 * 3);
      tester.view.devicePixelRatio = 3;
      addTearDown(tester.view.reset);

      final router = GoRouter(
        initialLocation: '/library',
        routes: <RouteBase>[
          StatefulShellRoute.indexedStack(
            builder: (
              BuildContext context,
              GoRouterState state,
              StatefulNavigationShell shell,
            ) => AdaptiveShell(shell: shell),
            branches: <StatefulShellBranch>[
              StatefulShellBranch(
                routes: <RouteBase>[
                  GoRoute(
                    path: '/reading',
                    builder: (BuildContext _, GoRouterState _) =>
                        const SizedBox.shrink(),
                  ),
                ],
              ),
              StatefulShellBranch(
                routes: <RouteBase>[
                  GoRoute(
                    path: '/library',
                    builder: (BuildContext _, GoRouterState _) =>
                        const LibraryScreen(),
                  ),
                ],
              ),
              StatefulShellBranch(
                routes: <RouteBase>[
                  GoRoute(
                    path: '/collections',
                    builder: (BuildContext _, GoRouterState _) =>
                        const SizedBox.shrink(),
                  ),
                ],
              ),
              StatefulShellBranch(
                routes: <RouteBase>[
                  GoRoute(
                    path: '/settings',
                    builder: (BuildContext _, GoRouterState _) =>
                        const SizedBox.shrink(),
                  ),
                ],
              ),
              StatefulShellBranch(
                routes: <RouteBase>[
                  GoRoute(
                    path: '/search',
                    builder: (BuildContext _, GoRouterState _) =>
                        const SizedBox.shrink(),
                  ),
                ],
              ),
            ],
          ),
        ],
      );
      addTearDown(router.dispose);

      await tester.pumpWidget(
        ProviderScope(
          overrides: <Override>[
            serverStoreProvider.overrideWithValue(InMemoryServerStore()),
            settingsStoreProvider.overrideWithValue(InMemorySettingsStore()),
            localCatalogDatabaseProvider.overrideWithValue(db),
            progressDatabaseProvider.overrideWith((Ref ref) {
              final pDb = ProgressDatabase(NativeDatabase.memory());
              ref.onDispose(pDb.close);
              return pDb;
            }),
            localComicsStorageProvider.overrideWithValue(
              LocalComicsStorage(rootResolver: () async => tempDir),
            ),
          ],
          child: MaterialApp.router(
            locale: const Locale('zh'),
            localizationsDelegates: appLocalizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            theme: AppTheme.light(),
            routerConfig: router,
          ),
        ),
      );
      await tester.pumpAndSettle();

      // 底部悬浮 dock 栏在手机形态下可见。
      expect(find.byType(FloatingNavBar), findsOneWidget);
      expect(find.byKey(const Key('series-local:s_1')), findsOneWidget);

      // 长按系列封面弹出上下文菜单，菜单应挂在根 Navigator 上方（不在 AdaptiveShell 内部）。
      await tester.longPress(find.byKey(const Key('series-local:s_1')));
      await tester.pumpAndSettle();
      final editMenuItem = find.text('编辑信息');
      expect(editMenuItem, findsOneWidget);
      expect(
        find.ancestor(of: editMenuItem, matching: find.byType(AdaptiveShell)),
        findsNothing,
      );

      // 点击「编辑信息」进入编辑面板。
      await tester.tap(editMenuItem);
      await tester.pumpAndSettle();

      final sheet = find.byKey(const Key('edit-local-series-sheet'));
      final saveButton = find.byKey(const Key('edit-series-save'));
      expect(sheet, findsOneWidget);
      expect(saveButton, findsOneWidget);

      // 核心断言：编辑面板挂载在根 Navigator 路由上，层级高于 AdaptiveShell 与底部 dock 栏。
      expect(
        find.ancestor(of: sheet, matching: find.byType(AdaptiveShell)),
        findsNothing,
      );

      // 修改标题并直接点击最底部的确定按钮，不应被 dock 栏拦截。
      await tester.enterText(
        find.byKey(const Key('edit-series-title-field')),
        '修改后的标题',
      );
      await tester.tap(saveButton);
      await tester.pumpAndSettle();

      expect(sheet, findsNothing);
      final updated = await db.localSeriesById('local:s_1');
      expect(updated?.title, '修改后的标题');
    });
  });
}
