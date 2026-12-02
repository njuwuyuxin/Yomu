import 'dart:io';

import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:yomu/src/data/local/local_catalog_database.dart';
import 'package:yomu/src/data/local/local_comics_storage.dart';
import 'package:yomu/src/providers/progress_providers.dart';
import 'package:yomu/src/providers/source_registry_provider.dart';
import 'package:yomu/src/providers/wifi_transfer_provider.dart';
import 'package:yomu/src/widgets/local_auto_organize_sheet.dart';
import 'package:yomu/src/widgets/wifi_transfer_sheet.dart';
import 'package:yomu_design_system/yomu_design_system.dart';

import 'golden_harness.dart';

final class _FixedWifiTransferController extends WifiTransferController {
  @override
  WifiTransferState build() => WifiTransferState(
    running: true,
    urls: const <String>['http://192.168.1.42:8080'],
    pinEnabled: true,
    pin: '482910',
    receivedCount: 2,
    logs: <WifiTransferEvent>[
      WifiTransferEvent(
        fileName: 'Delicious in Dungeon Vol.05.cbz',
        kind: WifiTransferEventKind.imported,
        timestamp: DateTime.utc(2026, 11, 20, 14, 30),
        importedCount: 1,
      ),
      WifiTransferEvent(
        fileName: 'Broken Archive.zip',
        kind: WifiTransferEventKind.failed,
        timestamp: DateTime.utc(2026, 11, 20, 14, 28),
        errorDetail: 'corruptArchive',
      ),
    ],
  );

  @override
  Future<void> start() async {}

  @override
  Future<void> stop() async {}
}

Widget _frostedSheetFrame(ThemeData theme, Widget child) {
  final eink = AppTheme.isEink(theme);
  return Scaffold(
    body: Align(
      alignment: Alignment.bottomCenter,
      child: FrostedSurface(
        kind: AppMaterialKind.sheet,
        material: AppMaterial.resolve(
          AppMaterialKind.sheet,
          eink: eink,
          dark: theme.brightness == Brightness.dark,
        ),
        shape: AppShapes.sheet(eink: eink),
        child: Material(type: MaterialType.transparency, child: child),
      ),
    ),
  );
}

Future<void> _pumpWifiTransfer(
  WidgetTester tester, {
  required Size size,
  required ThemeData theme,
}) => pumpGoldenScreen(
  tester,
  size: size,
  theme: theme,
  overrides: <Override>[
    wifiTransferProvider.overrideWith(_FixedWifiTransferController.new),
  ],
  screen: _frostedSheetFrame(theme, const WifiTransferSheet()),
);

Future<LocalCatalogDatabase> _seedAutoOrganizeDb() async {
  final db = LocalCatalogDatabase(NativeDatabase.memory());
  final t0 = DateTime.utc(2026, 11, 1);

  Future<void> addSeriesWithBook({
    required String seriesId,
    required String seriesTitle,
    required String bookId,
    required String bookName,
    String authorsJson = '[]',
    int bookNumber = 1,
  }) async {
    await db
        .into(db.localSeriesRows)
        .insert(
          LocalSeriesRowsCompanion.insert(
            id: seriesId,
            title: seriesTitle,
            titleSort: seriesTitle.toLowerCase(),
            authorsJson: Value<String>(authorsJson),
            createdAt: t0,
            updatedAt: t0,
          ),
        );
    await db
        .into(db.localBooksRows)
        .insert(
          LocalBooksRowsCompanion.insert(
            id: bookId,
            seriesId: seriesId,
            name: bookName,
            number: Value<String>('$bookNumber'),
            numberSort: Value<double>(bookNumber.toDouble()),
            pagesCount: 180,
            sizeBytes: 12000000,
            storageKind: 'cbz',
            relativePath: '$seriesId/$bookId.cbz',
            createdAt: t0,
          ),
        );
  }

  // Group 1: sameNormalizedTitle
  await addSeriesWithBook(
    seriesId: 'local:s_dd_1',
    seriesTitle: 'Delicious in Dungeon Vol. 1',
    bookId: 'local:b_dd_1',
    bookName: 'Delicious in Dungeon Vol. 1',
    bookNumber: 1,
  );
  await addSeriesWithBook(
    seriesId: 'local:s_dd_2',
    seriesTitle: 'Delicious in Dungeon Vol. 2',
    bookId: 'local:b_dd_2',
    bookName: 'Delicious in Dungeon Vol. 2',
    bookNumber: 2,
  );

  // Group 2: bookTitleMatch (scattered folder names, matching book titles)
  await addSeriesWithBook(
    seriesId: 'local:s_wha_a',
    seriesTitle: 'Downloads Batch A',
    bookId: 'local:b_wha_1',
    bookName: 'Witch Hat Atelier Vol. 1',
    bookNumber: 1,
  );
  await addSeriesWithBook(
    seriesId: 'local:s_wha_b',
    seriesTitle: 'Downloads Batch B',
    bookId: 'local:b_wha_2',
    bookName: 'Witch Hat Atelier Vol. 2',
    bookNumber: 2,
  );

  // Group 3: authorPrefixMatch
  await addSeriesWithBook(
    seriesId: 'local:s_fr_1',
    seriesTitle: 'Frieren',
    bookId: 'local:b_fr_1',
    bookName: 'Frieren Vol. 1',
    authorsJson: '["Kanehito Yamada"]',
    bookNumber: 1,
  );
  await addSeriesWithBook(
    seriesId: 'local:s_fr_2',
    seriesTitle: 'Frieren: Beyond Journey End',
    bookId: 'local:b_fr_2',
    bookName: 'Frieren Side Story',
    authorsJson: '["Kanehito Yamada"]',
    bookNumber: 2,
  );

  return db;
}

Future<void> _pumpAutoOrganize(
  WidgetTester tester, {
  required Size size,
  required ThemeData theme,
}) async {
  final tempDir = Directory.systemTemp.createTempSync('yomu_auto_org_golden_');
  final db = await tester.runAsync(_seedAutoOrganizeDb);
  addTearDown(() async {
    await db!.close();
    if (tempDir.existsSync()) tempDir.deleteSync(recursive: true);
  });

  final eink = AppTheme.isEink(theme);
  await pumpGoldenScreen(
    tester,
    size: size,
    theme: theme,
    overrides: <Override>[
      localCatalogDatabaseProvider.overrideWithValue(db!),
      localComicsStorageProvider.overrideWithValue(
        LocalComicsStorage(rootResolver: () async => tempDir),
      ),
    ],
    screen: Scaffold(
      body: Align(
        alignment: Alignment.bottomCenter,
        child: Material(
          color: theme.colorScheme.surface,
          shape: AppShapes.sheet(eink: eink),
          clipBehavior: Clip.antiAlias,
          child: const Padding(
            padding: EdgeInsets.only(top: AppSpacing.md),
            child: LocalAutoOrganizeSheet(),
          ),
        ),
      ),
    ),
    realTimeSettle: true,
  );
}

void main() {
  setUpAll(loadAppFonts);

  testWidgets('wifi_transfer@phone_light', (WidgetTester tester) async {
    await _pumpWifiTransfer(
      tester,
      size: GoldenSizes.phone,
      theme: AppTheme.light(),
    );
    await expectGolden(tester, 'wifi_transfer@phone_light');
  });

  testWidgets('wifi_transfer@tablet_dark', (WidgetTester tester) async {
    await _pumpWifiTransfer(
      tester,
      size: GoldenSizes.tablet,
      theme: AppTheme.dark(),
    );
    await expectGolden(tester, 'wifi_transfer@tablet_dark');
  });

  testWidgets('wifi_transfer@eink', (WidgetTester tester) async {
    await _pumpWifiTransfer(
      tester,
      size: GoldenSizes.eink,
      theme: AppTheme.eink(),
    );
    await expectGolden(tester, 'wifi_transfer@eink');
  });

  testWidgets('local_auto_organize@phone_light', (WidgetTester tester) async {
    await _pumpAutoOrganize(
      tester,
      size: GoldenSizes.phone,
      theme: AppTheme.light(),
    );
    await expectGolden(tester, 'local_auto_organize@phone_light');
  });

  testWidgets('local_auto_organize@tablet_dark', (WidgetTester tester) async {
    await _pumpAutoOrganize(
      tester,
      size: GoldenSizes.tablet,
      theme: AppTheme.dark(),
    );
    await expectGolden(tester, 'local_auto_organize@tablet_dark');
  });

  testWidgets('local_auto_organize@eink', (WidgetTester tester) async {
    await _pumpAutoOrganize(
      tester,
      size: GoldenSizes.eink,
      theme: AppTheme.eink(),
    );
    await expectGolden(tester, 'local_auto_organize@eink');
  });
}
