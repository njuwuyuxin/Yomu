import 'dart:io';

import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:yomu/l10n/app_localizations.dart';
import 'package:yomu/l10n/l10n.dart';
import 'package:yomu/src/data/cache/http_cache_database.dart';
import 'package:yomu/src/data/local/external_roots_dao.dart';
import 'package:yomu/src/data/local/local_catalog_write_dao.dart';
import 'package:yomu/src/data/local/local_comics_storage.dart';
import 'package:yomu/src/data/local/local_catalog_database.dart';
import 'package:yomu/src/data/progress/progress_database.dart';
import 'package:yomu/src/data/settings_store.dart';
import 'package:yomu/src/providers/cache_providers.dart';
import 'package:yomu/src/providers/progress_providers.dart';
import 'package:yomu/src/providers/settings_provider.dart';
import 'package:yomu/src/providers/source_registry_provider.dart';
import 'package:yomu/src/screens/library_screen.dart';
import 'package:yomu/src/session/server_store.dart';
import 'package:yomu/src/session/session_controller.dart';
import 'package:yomu_design_system/yomu_design_system.dart';
import 'package:yomu_domain/yomu_domain.dart';
import 'package:yomu_local_archive/yomu_local_archive.dart';
import 'package:yomu_platform/yomu_platform.dart';

import 'support/fake_library.dart';
import 'support/fake_reader.dart';

/// LMB-10 目录模式：系统返回手势在书架页 = "返回上一级目录"，而不是退出 App。
///
/// 这里只挂 `LibraryScreen`（不带根壳），把"根页面要退出 App"留给外壳；
/// 外壳的二次确认见 `app_smoke_test.dart`。
void main() {
  testWidgets('目录模式：系统返回逐级退回上级目录，回到根目录前不离开书架页', (WidgetTester tester) async {
    final tempDir = Directory.systemTemp.createTempSync('yomu_folder_back_');
    addTearDown(() {
      if (tempDir.existsSync()) tempDir.deleteSync(recursive: true);
    });

    final db = LocalCatalogDatabase(NativeDatabase.memory());
    final cacheDb = HttpCacheDatabase(NativeDatabase.memory());
    addTearDown(() async {
      await db.close();
      await cacheDb.close();
    });

    // 外部原位挂载：SD Manga/Fantasy/Frieren/Vol.1.cbz
    await db.upsertMountedRoot(
      const MountedExternalRoot(
        id: 'r_sd',
        displayName: 'SD Manga',
        uriOrBookmark: '/sd/manga',
        kind: ExternalRootKind.localDirectory,
      ),
    );
    await db.insertImportedLocalBook(
      const LocalBookImportDraft(
        bookId: 'local:b1',
        seriesTitle: 'Frieren',
        bookName: 'Vol.1',
        number: '1',
        numberSort: 1,
        storageKind: 'ext_zip',
        relativePath: '/sd/manga/Fantasy/Frieren/Vol.1.cbz',
        sizeBytes: 1024,
        pages: <ArchivePageEntry>[
          ArchivePageEntry(
            number: 1,
            entryName: '01.png',
            uncompressedSize: 10,
          ),
        ],
        mountRootId: 'r_sd',
        sourceRelativePath: 'Fantasy/Frieren/Vol.1.cbz',
      ),
      generateSeriesId: () => 'local:s1',
    );

    final localBundle = SourceBundle(
      source: const LocalContentSource(),
      library: FakeLibraryRepository(
        series: const <Series>[
          Series(
            id: 'local:s1',
            libraryId: kLocalLibraryId,
            title: 'Frieren',
            booksCount: 1,
          ),
        ],
      ),
      reader: FakeReaderRepository(pageCount: 10),
      collections: FakeLibraryRepository(),
      readStatus: FakeLibraryRepository(),
    );

    await tester.pumpWidget(
      ProviderScope(
        overrides: <Override>[
          localCatalogDatabaseProvider.overrideWithValue(db),
          progressDatabaseProvider.overrideWith((Ref ref) {
            final pDb = ProgressDatabase(NativeDatabase.memory());
            ref.onDispose(pDb.close);
            return pDb;
          }),
          httpCacheDatabaseProvider.overrideWithValue(cacheDb),
          localComicsStorageProvider.overrideWithValue(
            LocalComicsStorage(rootResolver: () async => tempDir),
          ),
          serverStoreProvider.overrideWithValue(InMemoryServerStore()),
          settingsStoreProvider.overrideWithValue(InMemorySettingsStore()),
          sourceRegistryProvider.overrideWithValue(
            SourceRegistry(
              localBundle: localBundle,
              remoteBundles: const <String, SourceBundle>{},
            ),
          ),
        ],
        child: MaterialApp(
          locale: const Locale('en'),
          localizationsDelegates: appLocalizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          theme: AppTheme.light(),
          home: const LibraryScreen(),
        ),
      ),
    );
    await tester.pumpAndSettle();

    // 切到目录模式（本机书架有内容时才出现这个切换按钮）。
    await tester.tap(find.byKey(const Key('local-shelf-folder-toggle')));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('folder-node-SD Manga')), findsOneWidget);

    // 下钻两级：SD Manga -> Fantasy。
    await tester.tap(find.byKey(const Key('folder-node-SD Manga')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('folder-node-SD Manga/Fantasy')));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('folder-crumb-0')), findsOneWidget);
    expect(find.byKey(const Key('folder-crumb-1')), findsOneWidget);
    expect(find.byKey(const Key('folder-crumb-2')), findsNothing);

    // 系统返回 = 上一级：Fantasy 退回 SD Manga，而不是退出 App。
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('folder-crumb-0')), findsOneWidget);
    expect(find.byKey(const Key('folder-crumb-1')), findsNothing);
    expect(find.byType(LibraryScreen), findsOneWidget);
    expect(find.byKey(const Key('exit-confirm-snackbar')), findsNothing);

    // 再返回一次：回到逻辑根目录，仍然停在书架页。
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('folder-crumb-0')), findsNothing);
    expect(find.byKey(const Key('folder-node-SD Manga')), findsOneWidget);
    expect(find.byType(LibraryScreen), findsOneWidget);
  });
}
