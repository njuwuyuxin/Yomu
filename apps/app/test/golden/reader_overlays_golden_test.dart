import 'dart:typed_data';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:yomu/src/features/reader/reader_layout.dart';
import 'package:yomu/src/providers/reader_providers.dart';
import 'package:yomu/src/providers/reader_toc_providers.dart';
import 'package:yomu/src/widgets/reader_auto_unlock_bubble.dart';
import 'package:yomu/src/widgets/reader_palette.dart';
import 'package:yomu/src/widgets/reader_thumbnail_strip.dart';
import 'package:yomu/src/widgets/reader_toc_sheet.dart';
import 'package:yomu/src/widgets/scoped_source_scope.dart';
import 'package:yomu_design_system/yomu_design_system.dart';
import 'package:yomu_domain/yomu_domain.dart';
import 'package:yomu_reader/yomu_reader.dart';

import '../support/fake_library.dart';
import '../support/fake_reader.dart';
import '../support/test_source_overrides.dart';
import 'golden_harness.dart';

const List<BookChapter> _sampleChapters = <BookChapter>[
  BookChapter(title: 'Prologue · Entering the Dungeon', startPage: 1),
  BookChapter(title: 'Chapter 1 · Hot Pot', startPage: 12),
  BookChapter(title: 'Chapter 2 · Roast Basilisk', startPage: 44),
  BookChapter(title: 'Chapter 3 · Mandrake Omelette', startPage: 78),
  BookChapter(title: 'Afterword & Sketchbook', startPage: 112),
];

final List<PageBookmark> _sampleBookmarks = <PageBookmark>[
  PageBookmark(
    scope: kLocalSourceKey,
    bookId: 'b1',
    page: 14,
    note: 'Favorite spread',
    createdAt: DateTime.utc(2026, 11, 20, 10, 0),
  ),
  PageBookmark(
    scope: kLocalSourceKey,
    bookId: 'b1',
    page: 46,
    note: '',
    createdAt: DateTime.utc(2026, 11, 20, 11, 30),
  ),
];

Future<void> _pumpTocSheet(
  WidgetTester tester, {
  required Size size,
  required ThemeData theme,
}) {
  final isEink = AppTheme.isEink(theme);
  final palette = ReaderPalette.of(isEink: isEink);
  const tocQuery = (sourceKey: kLocalSourceKey, bookId: 's1-b1');
  final library = FakeLibraryRepository();

  return pumpGoldenScreen(
    tester,
    size: size,
    theme: theme,
    overrides: <Override>[
      ...testSourceOverrides(library: library),
      bookChaptersProvider(tocQuery).overrideWithValue(
        const AsyncValue<List<BookChapter>>.data(_sampleChapters),
      ),
      bookBookmarksProvider(tocQuery).overrideWithValue(
        AsyncValue<List<PageBookmark>>.data(_sampleBookmarks),
      ),
    ],
    screen: Scaffold(
      backgroundColor: palette.background,
      body: Align(
        alignment: Alignment.bottomCenter,
        child: ScopedSourceScope(
          sourceKey: kLocalSourceKey,
          child: FrostedSurface(
            kind: AppMaterialKind.sheet,
            material: AppMaterial.resolve(
              AppMaterialKind.sheet,
              eink: isEink,
              dark: !isEink,
            ),
            shape: AppShapes.sheet(eink: isEink),
            child: Material(
              type: MaterialType.transparency,
              child: ReaderTocSheet(
                seriesId: 's1',
                currentBookId: 's1-b1',
                sourceKey: kLocalSourceKey,
                palette: palette,
                direction: ReadingDirection.rightToLeft,
                currentPage: 14,
                onJump: (_) {},
              ),
            ),
          ),
        ),
      ),
    ),
  );
}

Future<void> _pumpThumbnailStrip(
  WidgetTester tester, {
  required Size size,
  required ThemeData theme,
  required ReadingMode mode,
  int page = 3,
}) async {
  final isEink = AppTheme.isEink(theme);
  final palette = ReaderPalette.of(isEink: isEink);
  final reader = FakeReaderRepository(pageCount: 12);
  final pages = await reader.pages('b1');
  final pageBytes = <Uint8List>[];
  for (var p = 1; p <= 3; p++) {
    final bytes = await reader.warmPage(p);
    if (bytes != null) pageBytes.add(bytes);
  }
  final layout = ReaderLayout(pages: pages, mode: mode, page: page);

  await pumpGoldenScreen(
    tester,
    size: size,
    theme: theme,
    precacheImages: pageBytes,
    realTimeSettle: true,
    overrides: <Override>[...testSourceOverrides(reader: reader)],
    screen: Scaffold(
      backgroundColor: palette.background,
      body: Align(
        alignment: Alignment.bottomCenter,
        child: ScopedSourceScope(
          sourceKey: kLocalSourceKey,
          child: FrostedSurface(
            kind: AppMaterialKind.bar,
            material: AppMaterial.resolve(
              AppMaterialKind.bar,
              eink: isEink,
              dark: !isEink,
            ),
            shape: AppShapes.sheet(eink: isEink),
            child: Padding(
              padding: const EdgeInsets.only(bottom: AppSpacing.md),
              child: ReaderThumbnailStrip(
                bookId: 'b1',
                layout: layout,
                palette: palette,
                onJump: (_) {},
              ),
            ),
          ),
        ),
      ),
    ),
  );
}

Future<void> _pumpAutoUnlockBubble(
  WidgetTester tester, {
  required Size size,
  required ThemeData theme,
}) async {
  final isEink = AppTheme.isEink(theme);
  final palette = ReaderPalette.of(isEink: isEink);
  final reader = FakeReaderRepository();
  final page1 = await reader.warmPage(1);
  const query = (sourceKey: kLocalSourceKey, bookId: 'b1');

  await pumpGoldenScreen(
    tester,
    size: size,
    theme: theme,
    settle: false,
    precacheImages: page1 == null ? const <Uint8List>[] : <Uint8List>[page1],
    overrides: <Override>[
      readerAutoUnlockedHintProvider(query)
          .overrideWithValue(const AsyncValue<bool>.data(true)),
    ],
    screen: Scaffold(
      backgroundColor: palette.background,
      body: Stack(
        fit: StackFit.expand,
        children: <Widget>[
          if (page1 != null)
            Center(child: Image.memory(page1, fit: BoxFit.contain)),
          ReaderAutoUnlockBubble(
            bookQuery: query,
            palette: palette,
            chromeVisible: false,
            displayDuration: const Duration(minutes: 5),
          ),
        ],
      ),
    ),
  );
  // 推进首帧 postFrameCallback 与标准淡入动效至完全可见，但远早于 5 分钟自动收起。
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 400));
  await tester.pump();
}

void main() {
  setUpAll(loadAppFonts);

  testWidgets('reader_toc@phone_light', (WidgetTester tester) async {
    await _pumpTocSheet(
      tester,
      size: GoldenSizes.phone,
      theme: AppTheme.light(),
    );
    await expectGolden(tester, 'reader_toc@phone_light');
  });

  testWidgets('reader_toc@tablet_dark', (WidgetTester tester) async {
    await _pumpTocSheet(
      tester,
      size: GoldenSizes.tablet,
      theme: AppTheme.dark(),
    );
    await expectGolden(tester, 'reader_toc@tablet_dark');
  });

  testWidgets('reader_toc@eink', (WidgetTester tester) async {
    await _pumpTocSheet(tester, size: GoldenSizes.eink, theme: AppTheme.eink());
    await expectGolden(tester, 'reader_toc@eink');
  });

  testWidgets('reader_thumbnail_strip@phone_light', (
    WidgetTester tester,
  ) async {
    await _pumpThumbnailStrip(
      tester,
      size: GoldenSizes.phone,
      theme: AppTheme.light(),
      mode: ReadingMode.paged,
    );
    await expectGolden(tester, 'reader_thumbnail_strip@phone_light');
  });

  testWidgets('reader_thumbnail_strip@tablet_dark', (
    WidgetTester tester,
  ) async {
    await _pumpThumbnailStrip(
      tester,
      size: GoldenSizes.tablet,
      theme: AppTheme.dark(),
      mode: ReadingMode.doublePage,
    );
    await expectGolden(tester, 'reader_thumbnail_strip@tablet_dark');
  });

  testWidgets('reader_thumbnail_strip@eink', (WidgetTester tester) async {
    await _pumpThumbnailStrip(
      tester,
      size: GoldenSizes.eink,
      theme: AppTheme.eink(),
      mode: ReadingMode.paged,
    );
    await expectGolden(tester, 'reader_thumbnail_strip@eink');
  });

  testWidgets('reader_auto_unlock_bubble@phone_light', (
    WidgetTester tester,
  ) async {
    await _pumpAutoUnlockBubble(
      tester,
      size: GoldenSizes.phone,
      theme: AppTheme.light(),
    );
    await expectGolden(tester, 'reader_auto_unlock_bubble@phone_light');
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('reader_auto_unlock_bubble@tablet_dark', (
    WidgetTester tester,
  ) async {
    await _pumpAutoUnlockBubble(
      tester,
      size: GoldenSizes.tablet,
      theme: AppTheme.dark(),
    );
    await expectGolden(tester, 'reader_auto_unlock_bubble@tablet_dark');
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('reader_auto_unlock_bubble@eink', (WidgetTester tester) async {
    await _pumpAutoUnlockBubble(
      tester,
      size: GoldenSizes.eink,
      theme: AppTheme.eink(),
    );
    await expectGolden(tester, 'reader_auto_unlock_bubble@eink');
    await tester.pumpWidget(const SizedBox.shrink());
  });
}
