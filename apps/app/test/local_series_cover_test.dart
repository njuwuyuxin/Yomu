import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:yomu/l10n/app_localizations.dart';
import 'package:yomu/l10n/l10n.dart';
import 'package:yomu/src/data/action_result.dart';
import 'package:yomu/src/data/local/local_catalog_cover_dao.dart';
import 'package:yomu/src/data/local/local_catalog_query_dao.dart';
import 'package:yomu/src/data/local/local_catalog_write_dao.dart';
import 'package:yomu/src/data/local/local_comics_storage.dart';
import 'package:yomu/src/data/local/local_catalog_database.dart';
import 'package:yomu/src/data/progress/progress_database.dart';
import 'package:yomu/src/data/settings_store.dart';
import 'package:yomu/src/providers/local_cover_actions_provider.dart';
import 'package:yomu/src/providers/local_import_provider.dart';
import 'package:yomu/src/providers/progress_providers.dart';
import 'package:yomu/src/providers/settings_provider.dart';
import 'package:yomu/src/providers/source_registry_provider.dart';
import 'package:yomu/src/session/server_store.dart';
import 'package:yomu/src/session/session_controller.dart';
import 'package:yomu/src/widgets/scoped_source_scope.dart';
import 'package:yomu/src/widgets/series_shelf_tile.dart';
import 'package:yomu_design_system/yomu_design_system.dart';
import 'package:yomu_domain/yomu_domain.dart';
import 'package:yomu_local_archive/yomu_local_archive.dart';

class _TestImagePicker implements ComicFilePicker {
  PickedComicFile? nextSingleImage;
  int pickSingleImageCalls = 0;
  int clearTempCalls = 0;

  @override
  Future<List<PickedComicFile>> pickArchiveFiles() async =>
      const <PickedComicFile>[];

  @override
  Future<String?> pickComicDirectory() async => null;

  @override
  Future<List<PickedComicFile>> pickImagePages() async =>
      const <PickedComicFile>[];

  @override
  Future<PickedComicFile?> pickSingleImage() async {
    pickSingleImageCalls++;
    return nextSingleImage;
  }

  @override
  Future<void> clearTemporaryCache() async {
    clearTempCalls++;
  }
}

Uint8List _fixtureCover(String name) =>
    File('test/fixtures/covers/$name.png').readAsBytesSync();

Future<Uint8List> _makeSolidPng(
  int width,
  int height, {
  Color color = const Color(0xFF2B6CB0),
}) async {
  final recorder = ui.PictureRecorder();
  ui.Canvas(recorder).drawRect(
    ui.Rect.fromLTWH(0, 0, width.toDouble(), height.toDouble()),
    ui.Paint()..color = color,
  );
  final picture = recorder.endRecording();
  final image = await picture.toImage(width, height);
  picture.dispose();
  final data = await image.toByteData(format: ui.ImageByteFormat.png);
  image.dispose();
  return data!.buffer.asUint8List();
}

Future<({int width, int height})> _decodeDimensions(Uint8List bytes) async {
  final buffer = await ui.ImmutableBuffer.fromUint8List(bytes);
  final descriptor = await ui.ImageDescriptor.encoded(buffer);
  final size = (width: descriptor.width, height: descriptor.height);
  descriptor.dispose();
  buffer.dispose();
  return size;
}

Future<void> _seedBookWithCover(
  LocalCatalogDatabase db,
  Directory tempDir, {
  required String seriesId,
  required String seriesTitle,
  required String bookId,
  required String bookName,
  required String number,
  required double numberSort,
  required Uint8List coverBytes,
}) async {
  final coverRel = 'covers/${bookId.replaceAll(':', '_')}.png';
  final coverFile = File('${tempDir.path}/$coverRel');
  coverFile.parent.createSync(recursive: true);
  coverFile.writeAsBytesSync(coverBytes, flush: true);

  await db.insertImportedLocalBook(
    LocalBookImportDraft(
      bookId: bookId,
      seriesIdOverride: seriesId,
      seriesTitle: seriesTitle,
      bookName: bookName,
      number: number,
      numberSort: numberSort,
      storageKind: 'zip',
      relativePath: 'books/${bookId.replaceAll(':', '_')}.cbz',
      sizeBytes: 1024,
      coverThumbPath: coverRel,
      pages: const <ArchivePageEntry>[
        ArchivePageEntry(number: 1, entryName: '01.png', uncompressedSize: 100),
      ],
    ),
    generateSeriesId: () => seriesId,
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('手动设置本地系列封面（单行本封面 + 上传自定义图片）', () {
    late Directory tempDir;
    late LocalCatalogDatabase db;
    late ProgressDatabase progressDb;
    late _TestImagePicker picker;

    setUp(() {
      tempDir = Directory.systemTemp.createTempSync('yomu_series_cover_');
      db = LocalCatalogDatabase(NativeDatabase.memory());
      progressDb = ProgressDatabase(NativeDatabase.memory());
      picker = _TestImagePicker();
    });

    tearDown(() async {
      // 等未 await 的后台书架刷新微任务落地再关内存库，避免 Drift 报重开已关闭库。
      await Future<void>.delayed(const Duration(milliseconds: 20));
      await db.close();
      await progressDb.close();
      if (tempDir.existsSync()) tempDir.deleteSync(recursive: true);
    });

    List<Override> buildOverrides() => <Override>[
      serverStoreProvider.overrideWithValue(InMemoryServerStore()),
      settingsStoreProvider.overrideWithValue(InMemorySettingsStore()),
      localCatalogDatabaseProvider.overrideWithValue(db),
      progressDatabaseProvider.overrideWithValue(progressDb),
      localComicsStorageProvider.overrideWithValue(
        LocalComicsStorage(rootResolver: () async => tempDir),
      ),
      comicFilePickerProvider.overrideWithValue(picker),
    ];

    test('支持在系列内任意单行本封面之间切换，并拒绝跨系列或不存在的 bookId', () async {
      final c1 = _fixtureCover('c1');
      final c2 = _fixtureCover('c2');
      final c3 = _fixtureCover('c3');

      await _seedBookWithCover(
        db,
        tempDir,
        seriesId: 'local:s_main',
        seriesTitle: '芙莉莲',
        bookId: 'local:b_1',
        bookName: '第 1 卷',
        number: '1',
        numberSort: 1,
        coverBytes: c1,
      );
      await _seedBookWithCover(
        db,
        tempDir,
        seriesId: 'local:s_main',
        seriesTitle: '芙莉莲',
        bookId: 'local:b_2',
        bookName: '第 2 卷',
        number: '2',
        numberSort: 2,
        coverBytes: c2,
      );
      await _seedBookWithCover(
        db,
        tempDir,
        seriesId: 'local:s_other',
        seriesTitle: '其他系列',
        bookId: 'local:b_other',
        bookName: '单卷',
        number: '1',
        numberSort: 1,
        coverBytes: c3,
      );

      final container = ProviderContainer(overrides: buildOverrides());
      addTearDown(container.dispose);

      final repo = container.read(localLibraryRepositoryProvider);
      final covers = container.read(localCoverActionsProvider);

      expect(await repo.seriesCover('local:s_main'), c1);

      // 切换到第 2 卷封面
      final ok = await covers.setSeriesCoverFromBook(
        seriesId: 'local:s_main',
        bookId: 'local:b_2',
      );
      expect(ok.valueOrNull, isTrue);
      expect(await repo.seriesCover('local:s_main'), c2);
      final cfg = await db.localSeriesCoverConfig('local:s_main');
      expect(cfg?.coverBookId, 'local:b_2');
      expect(cfg?.customCoverPath, isNull);

      // 跨系列书籍与不存在书籍均应拒绝且不破坏现有配置
      expect(
        (await covers.setSeriesCoverFromBook(
          seriesId: 'local:s_main',
          bookId: 'local:b_other',
        )).valueOrNull,
        isFalse,
      );
      expect(
        (await covers.setSeriesCoverFromBook(
          seriesId: 'local:s_main',
          bookId: 'local:missing',
        )).valueOrNull,
        isFalse,
      );
      expect(await repo.seriesCover('local:s_main'), c2);
    });

    test('上传自定义宽图不裁切半幅，切回单行本封面时自动回收孤立自定义封面文件', () async {
      final c1 = _fixtureCover('c1');
      final c2 = _fixtureCover('c2');
      final wideImage = await _makeSolidPng(200, 100);

      await _seedBookWithCover(
        db,
        tempDir,
        seriesId: 'local:s_wide',
        seriesTitle: '宽图测试',
        bookId: 'local:b_w1',
        bookName: 'Vol.1',
        number: '1',
        numberSort: 1,
        coverBytes: c1,
      );
      await _seedBookWithCover(
        db,
        tempDir,
        seriesId: 'local:s_wide',
        seriesTitle: '宽图测试',
        bookId: 'local:b_w2',
        bookName: 'Vol.2',
        number: '2',
        numberSort: 2,
        coverBytes: c2,
      );

      final container = ProviderContainer(overrides: buildOverrides());
      addTearDown(container.dispose);

      final repo = container.read(localLibraryRepositoryProvider);
      final covers = container.read(localCoverActionsProvider);

      final uploaded = await covers.setSeriesCustomCoverBytes(
        seriesId: 'local:s_wide',
        imageBytes: wideImage,
      );
      expect(uploaded.valueOrNull, isTrue);

      final cfgAfterUpload = await db.localSeriesCoverConfig('local:s_wide');
      final customRelPath = cfgAfterUpload?.customCoverPath;
      expect(customRelPath, isNotNull);
      final customFile = File('${tempDir.path}/$customRelPath');
      expect(customFile.existsSync(), isTrue);

      final storedCover = await repo.seriesCover('local:s_wide');
      expect(storedCover, isNotNull);
      final dims = await _decodeDimensions(storedCover!);
      // 保留完整 2:1 宽图比例，不会被当成连体封皮裁切半幅
      expect(dims.width / dims.height, closeTo(2.0, 0.05));

      // 切换回第 2 卷封面后，旧孤立自定义封面文件应被安全删除
      final switched = await covers.setSeriesCoverFromBook(
        seriesId: 'local:s_wide',
        bookId: 'local:b_w2',
      );
      expect(switched.valueOrNull, isTrue);
      expect(customFile.existsSync(), isFalse);
      expect(await repo.seriesCover('local:s_wide'), c2);
    });

    test('阅读器共享的封面路径在切换系列封面时不会误删书籍缩略图文件', () async {
      final pagesDir = Directory('${tempDir.path}/books/b_shared/pages')
        ..createSync(recursive: true);
      final validPng = await _makeSolidPng(40, 60);
      await File('${pagesDir.path}/01.png').writeAsBytes(validPng, flush: true);

      await db.insertImportedLocalBook(
        const LocalBookImportDraft(
          bookId: 'local:b_shared_1',
          seriesIdOverride: 'local:s_shared',
          seriesTitle: '共享封面测试',
          bookName: 'Vol.1',
          number: '1',
          numberSort: 1,
          storageKind: 'folder',
          relativePath: 'books/b_shared/pages',
          sizeBytes: 100,
          pages: <ArchivePageEntry>[
            ArchivePageEntry(
              number: 1,
              entryName: '01.png',
              uncompressedSize: 100,
            ),
          ],
        ),
        generateSeriesId: () => 'local:s_shared',
      );
      await _seedBookWithCover(
        db,
        tempDir,
        seriesId: 'local:s_shared',
        seriesTitle: '共享封面测试',
        bookId: 'local:b_shared_2',
        bookName: 'Vol.2',
        number: '2',
        numberSort: 2,
        coverBytes: _fixtureCover('c2'),
      );

      final container = ProviderContainer(overrides: buildOverrides());
      addTearDown(container.dispose);

      final covers = container.read(localCoverActionsProvider);
      // 阅读器将第 1 页同时设为 book 1 和 series 的封面（两者指向同一个文件）
      expect(
        (await covers.setCoverFromBookPage(
          bookId: 'local:b_shared_1',
          seriesId: 'local:s_shared',
          pageNumber: 1,
        )).valueOrNull,
        isTrue,
      );
      final sharedPath = (await db.localSeriesCoverConfig('local:s_shared'))!
          .customCoverPath!;
      final sharedFile = File('${tempDir.path}/$sharedPath');
      expect(sharedFile.existsSync(), isTrue);

      // 切换系列封面为第 2 卷后，由于 book 1 仍引用该文件，不能删除磁盘文件
      expect(
        (await covers.setSeriesCoverFromBook(
          seriesId: 'local:s_shared',
          bookId: 'local:b_shared_2',
        )).valueOrNull,
        isTrue,
      );
      expect(sharedFile.existsSync(), isTrue);
    });

    test('pickAndSetSeriesCustomCover 覆盖取消、非法图片与成功上传三条分支', () async {
      final c1 = _fixtureCover('c1');
      await _seedBookWithCover(
        db,
        tempDir,
        seriesId: 'local:s_pick',
        seriesTitle: '选图测试',
        bookId: 'local:b_p1',
        bookName: 'Vol.1',
        number: '1',
        numberSort: 1,
        coverBytes: c1,
      );

      final container = ProviderContainer(overrides: buildOverrides());
      addTearDown(container.dispose);
      final covers = container.read(localCoverActionsProvider);
      final repo = container.read(localLibraryRepositoryProvider);

      // 1. 取消选择
      picker.nextSingleImage = null;
      expect(
        await covers.pickAndSetSeriesCustomCover(seriesId: 'local:s_pick'),
        isA<ActionCancelled<void>>(),
      );

      // 2. 非图片损坏文件
      picker.nextSingleImage = PickedComicFile(
        name: 'broken.png',
        openRead: () => Stream<List<int>>.value(utf8.encode('not-an-image')),
      );
      expect(
        await covers.pickAndSetSeriesCustomCover(seriesId: 'local:s_pick'),
        isA<ActionFailure<void>>(),
      );
      expect(picker.clearTempCalls, 1);
      expect(await repo.seriesCover('local:s_pick'), c1);

      // 3. 合法图片上传成功
      final validBytes = _fixtureCover('c4');
      picker.nextSingleImage = PickedComicFile(
        name: 'custom.png',
        openRead: () => Stream<List<int>>.value(validBytes),
        sizeBytes: validBytes.length,
      );
      expect(
        await covers.pickAndSetSeriesCustomCover(seriesId: 'local:s_pick'),
        isA<ActionSuccess<void>>(),
      );
      expect(picker.clearTempCalls, 2);
      final cfg = await db.localSeriesCoverConfig('local:s_pick');
      expect(cfg?.hasCustomCover, isTrue);
    });

    testWidgets('书架卡片长按菜单：点击「设置封面」可选择单行本封面或上传本地图片', (
      WidgetTester tester,
    ) async {
      final c1 = _fixtureCover('c1');
      final c2 = _fixtureCover('c2');
      final c5 = _fixtureCover('c5');

      await _seedBookWithCover(
        db,
        tempDir,
        seriesId: 'local:s_ui',
        seriesTitle: '迷宫饭',
        bookId: 'local:b_u1',
        bookName: '第 1 卷',
        number: '1',
        numberSort: 1,
        coverBytes: c1,
      );
      await _seedBookWithCover(
        db,
        tempDir,
        seriesId: 'local:s_ui',
        seriesTitle: '迷宫饭',
        bookId: 'local:b_u2',
        bookName: '第 2 卷',
        number: '2',
        numberSort: 2,
        coverBytes: c2,
      );
      final series = (await db.localSeriesById('local:s_ui'))!;

      await tester.pumpWidget(
        ProviderScope(
          overrides: <Override>[
            ...buildOverrides(),
            customCoverImageEncoderProvider.overrideWithValue(
              (Uint8List bytes) async => bytes,
            ),
          ],
          child: MaterialApp(
            locale: const Locale('zh'),
            localizationsDelegates: appLocalizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            theme: AppTheme.light(),
            home: ScopedSourceScope(
              sourceKey: kLocalSourceKey,
              child: Scaffold(
                body: Center(
                  child: SizedBox(
                    width: 160,
                    height: 260,
                    child: SeriesShelfTile(series: series),
                  ),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // 长按书架上的系列卡片弹出上下文菜单
      await tester.longPress(find.byKey(const Key('series-local:s_ui')));
      await tester.pumpAndSettle();

      expect(find.text('设置封面'), findsOneWidget);
      await tester.tap(find.text('设置封面'));
      await tester.pumpAndSettle();

      expect(find.byKey(const Key('local-series-cover-sheet')), findsOneWidget);
      // 默认选中第 1 卷
      expect(
        find.byKey(const Key('series-cover-selected-local:b_u1')),
        findsOneWidget,
      );
      expect(
        find.byKey(const Key('series-cover-selected-local:b_u2')),
        findsNothing,
      );

      // 选择第 2 卷作为系列封面
      await tester.tap(find.byKey(const Key('series-cover-book-local:b_u2')));
      await tester.pumpAndSettle();

      expect(find.byKey(const Key('local-series-cover-sheet')), findsNothing);
      expect(find.text('封面已更新'), findsOneWidget);
      expect(
        (await db.localSeriesCoverConfig('local:s_ui'))?.coverBookId,
        'local:b_u2',
      );

      // 再次长按打开抽屉，测试用户手动上传图片
      await tester.longPress(find.byKey(const Key('series-local:s_ui')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('设置封面'));
      await tester.pumpAndSettle();

      // 现在应高亮第 2 卷
      expect(
        find.byKey(const Key('series-cover-selected-local:b_u2')),
        findsOneWidget,
      );

      // 先测试取消上传 -> 抽屉保持打开
      picker.nextSingleImage = null;
      await tester.tap(find.byKey(const Key('series-cover-upload-button')));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('local-series-cover-sheet')), findsOneWidget);

      // 再测试成功上传 -> 抽屉关闭并落盘自定义封面
      picker.nextSingleImage = PickedComicFile(
        name: 'my_cover.png',
        openRead: () => Stream<List<int>>.value(c5),
        sizeBytes: c5.length,
      );
      await tester.tap(find.byKey(const Key('series-cover-upload-button')));
      for (var i = 0; i < 10; i++) {
        await tester.pump();
        final cfg = await tester.runAsync(() async {
          await Future<void>.delayed(const Duration(milliseconds: 20));
          return db.localSeriesCoverConfig('local:s_ui');
        });
        if (cfg?.hasCustomCover == true) break;
      }
      await tester.pumpAndSettle();

      expect(find.byKey(const Key('local-series-cover-sheet')), findsNothing);
      expect(
        (await db.localSeriesCoverConfig('local:s_ui'))?.hasCustomCover,
        isTrue,
      );

      // 再次打开抽屉：应高亮自定义封面卡片，且单行本均未标选中；点回第 1 卷可切回单行本封面
      await tester.longPress(find.byKey(const Key('series-local:s_ui')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('设置封面'));
      await tester.pumpAndSettle();

      expect(
        find.byKey(const Key('series-cover-custom-active')),
        findsOneWidget,
      );
      expect(
        find.byKey(const Key('series-cover-selected-local:b_u1')),
        findsNothing,
      );
      expect(
        find.byKey(const Key('series-cover-selected-local:b_u2')),
        findsNothing,
      );
      await tester.tap(find.byKey(const Key('series-cover-book-local:b_u1')));
      await tester.pumpAndSettle();

      final backToVol1 = await db.localSeriesCoverConfig('local:s_ui');
      expect(backToVol1?.hasCustomCover, isFalse);
      expect(backToVol1?.coverBookId, 'local:b_u1');
    });

    testWidgets('远程源系列长按菜单不展示「设置封面」', (WidgetTester tester) async {
      const remoteSeries = Series(
        id: 'remote-s1',
        libraryId: 'lib-1',
        title: 'Remote Manga',
        booksCount: 3,
        booksReadCount: 0,
        sourceKey: 'srv:demo',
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
                    key: const Key('open-remote-menu'),
                    onPressed: () => showSeriesMenu(context, ref, remoteSeries),
                    child: const Text('Menu'),
                  );
                },
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(const Key('open-remote-menu')));
      await tester.pumpAndSettle();

      expect(find.text('设置封面'), findsNothing);
      expect(find.text('查看详情'), findsOneWidget);
    });
  });
}
