import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:yomu/src/providers/library_providers.dart';
import 'package:yomu/src/providers/local_catalog_mutator_provider.dart';
import 'package:yomu/src/widgets/local_series_cover_sheet.dart';
import 'package:yomu_design_system/yomu_design_system.dart';
import 'package:yomu_domain/yomu_domain.dart';

import 'golden_harness.dart';

Uint8List _coverBytes(String name) =>
    File('test/fixtures/covers/$name.png').readAsBytesSync();

Future<void> _pumpCoverSheet(
  WidgetTester tester, {
  required Size logicalSize,
  required ThemeData theme,
}) async {
  const series = Series(
    id: 'local:s_golden',
    libraryId: 'local',
    title: 'Delicious in Dungeon',
    booksCount: 6,
    booksReadCount: 2,
    sourceKey: kLocalSourceKey,
  );

  final books = <Book>[
    for (var i = 1; i <= 6; i++)
      Book(
        id: 'local:b_$i',
        seriesId: series.id,
        name: 'Volume $i',
        number: '$i',
        pagesCount: 192,
        sourceKey: kLocalSourceKey,
      ),
  ];

  final covers = <String, Uint8List>{
    for (var i = 1; i <= 6; i++) 'local:b_$i': _coverBytes('c$i'),
  };

  await pumpGoldenScreen(
    tester,
    size: logicalSize,
    theme: theme,
    precacheImages: covers.values.toList(growable: false),
    overrides: <Override>[
      localSeriesCoverSheetDataProvider(series.id).overrideWithValue(
        AsyncValue<LocalSeriesCoverSheetData>.data(
          LocalSeriesCoverSheetData(
            books: books,
            coverBookId: 'local:b_2',
            customCoverPath: null,
          ),
        ),
      ),
      for (final entry in covers.entries)
        bookCoverProvider((sourceKey: kLocalSourceKey, id: entry.key))
            .overrideWithValue(AsyncValue<Uint8List?>.data(entry.value)),
    ],
    screen: Scaffold(
      body: Align(
        alignment: Alignment.bottomCenter,
        child: Material(
          color: theme.colorScheme.surface,
          shape: const RoundedRectangleBorder(
            borderRadius: BorderRadius.vertical(
              top: Radius.circular(AppRadii.xl),
            ),
          ),
          clipBehavior: Clip.antiAlias,
          child: const Padding(
            padding: EdgeInsets.only(top: AppSpacing.md),
            child: LocalSeriesCoverSheet(series: series),
          ),
        ),
      ),
    ),
  );
}

void main() {
  setUpAll(loadAppFonts);

  testWidgets('series_cover_sheet@phone_light', (WidgetTester tester) async {
    await _pumpCoverSheet(
      tester,
      logicalSize: GoldenSizes.phone,
      theme: AppTheme.light(),
    );
    await expectGolden(tester, 'series_cover_sheet@phone_light');
  });

  testWidgets('series_cover_sheet@tablet_dark', (WidgetTester tester) async {
    await _pumpCoverSheet(
      tester,
      logicalSize: GoldenSizes.tablet,
      theme: AppTheme.dark(),
    );
    await expectGolden(tester, 'series_cover_sheet@tablet_dark');
  });

  testWidgets('series_cover_sheet@eink', (WidgetTester tester) async {
    await _pumpCoverSheet(
      tester,
      logicalSize: GoldenSizes.eink,
      theme: AppTheme.eink(),
    );
    await expectGolden(tester, 'series_cover_sheet@eink');
  });
}
