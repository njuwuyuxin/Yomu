import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:yomu/l10n/app_localizations.dart';
import 'package:yomu/l10n/l10n.dart';
import 'package:yomu/src/data/local/external_directory_scanner.dart';
import 'package:yomu/src/data/local/external_roots_dao.dart';
import 'package:yomu/src/data/local/local_catalog_query_dao.dart';
import 'package:yomu/src/data/local/local_catalog_write_dao.dart';
import 'package:yomu/src/data/local/local_comics_storage.dart';
import 'package:yomu/src/data/local/local_curation_dao.dart';
import 'package:yomu/src/data/local/local_catalog_database.dart';
import 'package:yomu/src/data/progress/progress_database.dart';
import 'package:yomu/src/data/settings_store.dart';
import 'package:yomu/src/providers/local_catalog_actions_provider.dart';
import 'package:yomu/src/providers/progress_providers.dart';
import 'package:yomu/src/providers/settings_provider.dart';
import 'package:yomu/src/providers/source_registry_provider.dart';
import 'package:yomu/src/session/server_store.dart';
import 'package:yomu/src/session/session_controller.dart';
import 'package:yomu/src/widgets/local_auto_organize_sheet.dart';
import 'package:yomu/src/widgets/scoped_source_scope.dart';
import 'package:yomu/src/widgets/series_book_row.dart';
import 'package:yomu/src/widgets/series_context_menu.dart';
import 'package:yomu_design_system/yomu_design_system.dart';
import 'package:yomu_domain/yomu_domain.dart';
import 'package:yomu_local_archive/yomu_local_archive.dart';
import 'package:yomu_platform/yomu_platform.dart';

Uint8List _fakePng() {
  final b = ByteData(33)
    ..setUint32(8, 13)
    ..setUint32(16, 800)
    ..setUint32(20, 1200);
  final bytes = b.buffer.asUint8List();
  bytes.setRange(0, 8, const <int>[
    0x89,
    0x50,
    0x4E,
    0x47,
    0x0D,
    0x0A,
    0x1A,
    0x0A,
  ]);
  bytes.setRange(12, 16, const <int>[0x49, 0x48, 0x44, 0x52]);
  return bytes;
}

Uint8List _buildZip(Map<String, List<int>> entries) {
  final out = BytesBuilder();
  final cd = BytesBuilder();
  for (final e in entries.entries) {
    final offset = out.length;
    final nameBytes = utf8.encode(e.key);
    final data = Uint8List.fromList(e.value);
    final lfh = ByteData(30)
      ..setUint32(0, 0x04034b50, Endian.little)
      ..setUint16(4, 20, Endian.little)
      ..setUint16(6, 0x0800, Endian.little)
      ..setUint32(18, data.length, Endian.little)
      ..setUint32(22, data.length, Endian.little)
      ..setUint16(26, nameBytes.length, Endian.little);
    out
      ..add(lfh.buffer.asUint8List())
      ..add(nameBytes)
      ..add(data);
    final cfh = ByteData(46)
      ..setUint32(0, 0x02014b50, Endian.little)
      ..setUint16(4, 20, Endian.little)
      ..setUint16(6, 20, Endian.little)
      ..setUint16(8, 0x0800, Endian.little)
      ..setUint32(20, data.length, Endian.little)
      ..setUint32(24, data.length, Endian.little)
      ..setUint16(28, nameBytes.length, Endian.little)
      ..setUint32(42, offset, Endian.little);
    cd
      ..add(cfh.buffer.asUint8List())
      ..add(nameBytes);
  }
  final cdOffset = out.length;
  final cdBytes = cd.takeBytes();
  out.add(cdBytes);
  final eocd = ByteData(22)
    ..setUint32(0, 0x06054b50, Endian.little)
    ..setUint16(8, entries.length, Endian.little)
    ..setUint16(10, entries.length, Endian.little)
    ..setUint32(12, cdBytes.length, Endian.little)
    ..setUint32(16, cdOffset, Endian.little);
  out.add(eocd.buffer.asUint8List());
  return out.takeBytes();
}

Uint8List _buildEpubWithoutCollection(String dcTitle) =>
    _buildZip(<String, List<int>>{
      'mimetype': utf8.encode('application/epub+zip'),
      'META-INF/container.xml': utf8.encode(
        '<container><rootfiles><rootfile full-path="OEBPS/content.opf"/></rootfiles></container>',
      ),
      'OEBPS/content.opf': utf8.encode('''
<package version="3.0">
  <metadata xmlns:dc="http://purl.org/dc/elements/1.1/">
    <dc:title>$dcTitle</dc:title>
  </metadata>
  <manifest>
    <item id="p1" href="p1.xhtml" media-type="application/xhtml+xml"/>
    <item id="i1" href="01.png" media-type="image/png"/>
  </manifest>
  <spine page-progression-direction="rtl"><itemref idref="p1"/></spine>
</package>'''),
      'OEBPS/p1.xhtml': utf8.encode(
        '<html><body><img src="01.png"/></body></html>',
      ),
      'OEBPS/01.png': _fakePng(),
    });

Future<void> _seedBook(
  LocalCatalogDatabase db, {
  required String seriesId,
  required String seriesTitle,
  required String bookId,
  required String bookName,
  String number = '',
  double numberSort = 0,
  ReadingDirection direction = ReadingDirection.rightToLeft,
}) {
  return db.insertImportedLocalBook(
    LocalBookImportDraft(
      bookId: bookId,
      seriesIdOverride: seriesId,
      seriesTitle: seriesTitle,
      bookName: bookName,
      number: number,
      numberSort: numberSort,
      readingDirection: direction,
      storageKind: 'epub',
      relativePath: '$bookId.epub',
      sizeBytes: 128,
      pages: const <ArchivePageEntry>[
        ArchivePageEntry(number: 1, entryName: '01.png', uncompressedSize: 128),
      ],
    ),
    generateSeriesId: () => seriesId,
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('本地漫画手动移入系列与智能整理数据层', () {
    late Directory tempDir;
    late LocalCatalogDatabase db;
    late ProviderContainer container;

    setUp(() {
      tempDir = Directory.systemTemp.createTempSync('yomu_org_');
      db = LocalCatalogDatabase(NativeDatabase.memory());
      container = ProviderContainer(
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
      );
    });

    tearDown(() async {
      container.dispose();
      await db.close();
      if (tempDir.existsSync()) tempDir.deleteSync(recursive: true);
    });

    test('moveBooksToSeries 移出封面卷时自动更新原系列封面，移空原系列时清理并修正收藏集引用', () async {
      await _seedBook(
        db,
        seriesId: 'local:s_src',
        seriesTitle: '源系列',
        bookId: 'local:b_1',
        bookName: '第 1 卷',
        number: '1',
        numberSort: 1,
      );
      await _seedBook(
        db,
        seriesId: 'local:s_src',
        seriesTitle: '源系列',
        bookId: 'local:b_2',
        bookName: '第 2 卷',
        number: '2',
        numberSort: 2,
      );
      await _seedBook(
        db,
        seriesId: 'local:s_dst',
        seriesTitle: '目标系列',
        bookId: 'local:b_3',
        bookName: '第 3 卷',
        number: '3',
        numberSort: 3,
      );
      await db.insertLocalCollection(
        id: 'local:col_1',
        name: '追漫',
        seriesIds: const <String>['local:s_src', 'local:s_dst'],
      );

      final actions = container.read(localCatalogActionsProvider);

      // 先移动作为封面的 b_1：源系列未空，coverBookId 应自动切到剩余的 b_2
      final emptied1 = (await actions.moveBooksToSeries(
        bookIds: const <String>['local:b_1'],
        targetSeriesId: 'local:s_dst',
      )).valueOrNull;
      expect(emptied1, isEmpty);
      expect(
        (await db.localSeriesRowById('local:s_src'))?.coverBookId,
        'local:b_2',
      );
      expect((await db.localSeriesById('local:s_dst'))?.booksCount, 2);

      // 再移走最后一本 b_2：源系列被自动删除，收藏集引用去重收敛为 s_dst
      final emptied2 = (await actions.moveBooksToSeries(
        bookIds: const <String>['local:b_2'],
        targetSeriesId: 'local:s_dst',
      )).valueOrNull;
      expect(emptied2, const <String>{'local:s_src'});
      expect(await db.localSeriesById('local:s_src'), isNull);
      expect((await db.localSeriesById('local:s_dst'))?.booksCount, 3);
      expect(
        (await db.localCollectionById('local:col_1'))?.seriesIds,
        const <String>['local:s_dst'],
      );
    });

    test('moveBooksToNewSeries 新建系列并继承阅读方向，同时清理移空旧系列', () async {
      await _seedBook(
        db,
        seriesId: 'local:s_old',
        seriesTitle: '散装单本',
        bookId: 'local:b_only',
        bookName: '番外 01',
        direction: ReadingDirection.rightToLeft,
      );

      final created =
          (await container
                  .read(localCatalogActionsProvider)
                  .moveBooksToNewSeries(
                    bookIds: const <String>['local:b_only'],
                    title: '新建系列',
                  ))
              .valueOrNull;
      expect(created, isNotNull);
      expect(created!.emptiedSeriesIds, const <String>{'local:s_old'});
      expect(await db.localSeriesById('local:s_old'), isNull);

      final createdSeries = await db.localSeriesById(created.newSeriesId);
      expect(createdSeries?.title, '新建系列');
      expect(createdSeries?.booksCount, 1);
      expect(createdSeries?.readingDirection, ReadingDirection.rightToLeft);
    });

    test('智能整理识别跨目录零散系列并回填缺失卷号以正确排序', () async {
      await _seedBook(
        db,
        seriesId: 'local:s_a',
        seriesTitle: '网盘目录A',
        bookId: 'local:b_10',
        bookName: '迷宫饭 第10卷',
      );
      await _seedBook(
        db,
        seriesId: 'local:s_b',
        seriesTitle: '网盘目录B',
        bookId: 'local:b_2',
        bookName: '迷宫饭 第02卷',
      );
      await _seedBook(
        db,
        seriesId: 'local:s_c',
        seriesTitle: '迷宫饭 第01卷 [Kmoe]',
        bookId: 'local:b_1',
        bookName: '迷宫饭 第01卷 [Kmoe]',
      );

      final actions = container.read(localCatalogActionsProvider);
      final suggestions =
          (await actions.analyzeAutoOrganizeSuggestions()).valueOrNull!;
      expect(suggestions, hasLength(1));
      expect(suggestions.single.suggestedTitle, '迷宫饭');
      expect(suggestions.single.sourceSeriesIds, hasLength(3));

      final applied = (await actions.applyAutoOrganizeSuggestions(suggestions))
          .valueOrNull;
      expect(applied, 1);

      final series = (await db.queryLocalSeries()).items.single;
      expect(series.title, '迷宫饭');
      expect(series.booksCount, 3);
      final books = (await db.queryLocalSeriesBooks(series.id)).items;
      expect(books.map((b) => b.id), const <String>[
        'local:b_1',
        'local:b_2',
        'local:b_10',
      ]);
    });

    test('外部扫描跨通用目录自动按 EPUB dc:title 归并，且手动改组后增量重扫不回退', () async {
      final extDir = Directory.systemTemp.createTempSync('yomu_ext_epub_');
      addTearDown(() {
        if (extDir.existsSync()) extDir.deleteSync(recursive: true);
      });
      final d1 = Directory('${extDir.path}/Downloads')..createSync();
      final d2 = Directory('${extDir.path}/未整理')..createSync();
      File('${d1.path}/1001.epub')
          .writeAsBytesSync(_buildEpubWithoutCollection('葬送的芙莉莲 第01卷'));
      File('${d2.path}/1002.epub')
          .writeAsBytesSync(_buildEpubWithoutCollection('葬送的芙莉莲 第02卷'));

      final root = MountedExternalRoot(
        id: 'root_epub',
        displayName: 'EPUBs',
        uriOrBookmark: extDir.path,
        kind: ExternalRootKind.localDirectory,
      );
      await db.upsertMountedRoot(root);
      final scanner = ExternalDirectoryScanner(
        db: db,
        storage: LocalComicsStorage(rootResolver: () async => tempDir),
        bridge: ChannelExternalRootsBridge(),
        coverEncoder: (
          Uint8List raw, {
          required ReadingDirection direction,
        }) async => raw,
      );

      final first = await scanner.scanRoot(root);
      expect(first.added, 2);
      final initialSeries = (await db.queryLocalSeries()).items;
      expect(initialSeries, hasLength(1));
      expect(initialSeries.single.title, '葬送的芙莉莲');
      expect(initialSeries.single.booksCount, 2);

      // 手动将第 2 卷移至新系列后重新扫描，归属应被保留
      final books = (await db.queryLocalSeriesBooks(initialSeries.single.id))
          .items;
      final moved =
          (await container
                  .read(localCatalogActionsProvider)
                  .moveBooksToNewSeries(
                    bookIds: <String>[books.last.id],
                    title: '手工归档',
                  ))
              .valueOrNull;
      expect(moved, isNotNull);

      await scanner.scanRoot(root);
      final afterRescan = await db.localSeriesById(moved!.newSeriesId);
      expect(afterRescan?.booksCount, 1);
    });
  });

  group('手动移入/合并与智能整理 UI 交互', () {
    late Directory tempDir;
    late LocalCatalogDatabase db;

    setUp(() {
      tempDir = Directory.systemTemp.createTempSync('yomu_org_ui_');
      db = LocalCatalogDatabase(NativeDatabase.memory());
    });

    tearDown(() async {
      await db.close();
      if (tempDir.existsSync()) tempDir.deleteSync(recursive: true);
    });

    List<Override> buildOverrides() => <Override>[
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
    ];

    testWidgets('书架系列长按菜单：选择「合并到其他系列」后合并全部书籍到目标系列', (
      WidgetTester tester,
    ) async {
      await _seedBook(
        db,
        seriesId: 'local:s_1',
        seriesTitle: '迷宫饭 Vol.1',
        bookId: 'local:b_1',
        bookName: 'Vol.1',
      );
      await _seedBook(
        db,
        seriesId: 'local:s_2',
        seriesTitle: '迷宫饭',
        bookId: 'local:b_2',
        bookName: 'Vol.2',
      );
      final sourceSeries = (await db.localSeriesById('local:s_1'))!;

      await tester.pumpWidget(
        ProviderScope(
          overrides: buildOverrides(),
          child: MaterialApp(
            locale: const Locale('zh'),
            localizationsDelegates: appLocalizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            theme: AppTheme.light(),
            home: ScopedSourceScope(
              sourceKey: kLocalSourceKey,
              child: Scaffold(
                body: Consumer(
                  builder: (BuildContext context, WidgetRef ref, Widget? _) {
                    return ElevatedButton(
                      key: const Key('open-series-menu'),
                      onPressed: () =>
                          showSeriesMenu(context, ref, sourceSeries),
                      child: const Text('Menu'),
                    );
                  },
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(const Key('open-series-menu')));
      await tester.pumpAndSettle();

      await tester.tap(find.text('合并到其他系列'));
      await tester.pumpAndSettle();

      expect(
        find.byKey(const Key('local-series-picker-sheet')),
        findsOneWidget,
      );
      await tester.tap(find.byKey(const Key('local-series-pick-local:s_2')));
      await tester.pumpAndSettle();

      expect(await db.localSeriesById('local:s_1'), isNull);
      expect((await db.localSeriesById('local:s_2'))?.booksCount, 2);
    });

    testWidgets('详情页书行长按菜单：选择「移至其他系列」将单本漫画迁入目标系列', (WidgetTester tester) async {
      await _seedBook(
        db,
        seriesId: 'local:s_from',
        seriesTitle: '原系列',
        bookId: 'local:b_move',
        bookName: '错分卷',
      );
      await _seedBook(
        db,
        seriesId: 'local:s_from',
        seriesTitle: '原系列',
        bookId: 'local:b_stay',
        bookName: '保留卷',
      );
      await _seedBook(
        db,
        seriesId: 'local:s_to',
        seriesTitle: '正确系列',
        bookId: 'local:b_dest',
        bookName: '第 1 卷',
      );
      final targetBook = (await db.localBookById('local:b_move'))!;

      await tester.pumpWidget(
        ProviderScope(
          overrides: buildOverrides(),
          child: MaterialApp(
            locale: const Locale('zh'),
            localizationsDelegates: appLocalizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            theme: AppTheme.light(),
            home: ScopedSourceScope(
              sourceKey: kLocalSourceKey,
              child: Scaffold(
                body: SeriesBookRow(book: targetBook, onOpen: () async {}),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      await tester.longPress(find.byKey(const Key('book-local:b_move')));
      await tester.pumpAndSettle();

      await tester.tap(find.text('移至其他系列'));
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(const Key('local-series-pick-local:s_to')));
      await tester.pumpAndSettle();

      expect((await db.localSeriesById('local:s_from'))?.booksCount, 1);
      expect((await db.localSeriesById('local:s_to'))?.booksCount, 2);
    });

    testWidgets('智能整理预览抽屉支持改名并一键合并零散系列', (WidgetTester tester) async {
      await _seedBook(
        db,
        seriesId: 'local:s_m1',
        seriesTitle: '海贼王 第01卷',
        bookId: 'local:b_m1',
        bookName: '海贼王 第01卷',
      );
      await _seedBook(
        db,
        seriesId: 'local:s_m2',
        seriesTitle: '海贼王 第02卷',
        bookId: 'local:b_m2',
        bookName: '海贼王 第02卷',
      );

      await tester.pumpWidget(
        ProviderScope(
          overrides: buildOverrides(),
          child: MaterialApp(
            locale: const Locale('zh'),
            localizationsDelegates: appLocalizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            theme: AppTheme.light(),
            home: Scaffold(
              body: Consumer(
                builder: (BuildContext context, WidgetRef ref, Widget? _) {
                  return ElevatedButton(
                    key: const Key('open-auto-org'),
                    onPressed: () => showLocalAutoOrganizeSheet(context, ref),
                    child: const Text('Organize'),
                  );
                },
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(const Key('open-auto-org')));
      await tester.pumpAndSettle();

      expect(
        find.byKey(const Key('local-auto-organize-sheet')),
        findsOneWidget,
      );
      expect(find.byKey(const Key('auto-organize-item-0')), findsOneWidget);

      // 重命名建议标题
      await tester.tap(find.byKey(const Key('auto-organize-rename-0')));
      await tester.pumpAndSettle();
      await tester.enterText(
        find.byKey(const Key('auto-organize-rename-field')),
        'ONE PIECE 海贼王',
      );
      await tester.tap(find.byKey(const Key('auto-organize-rename-ok')));
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(const Key('auto-organize-apply')));
      await tester.pumpAndSettle();

      final remaining = (await db.queryLocalSeries()).items;
      expect(remaining, hasLength(1));
      expect(remaining.single.title, 'ONE PIECE 海贼王');
      expect(remaining.single.booksCount, 2);
    });
  });
}
