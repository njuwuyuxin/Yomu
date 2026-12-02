import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:yomu/src/providers/library_providers.dart';
import 'package:yomu/src/providers/reading_history_provider.dart';
import 'package:yomu/src/screens/history_screen.dart';
import 'package:yomu_design_system/yomu_design_system.dart';
import 'package:yomu_domain/yomu_domain.dart';

import 'golden_harness.dart';

Uint8List _coverBytes(String name) =>
    File('test/fixtures/covers/$name.png').readAsBytesSync();

const String _remoteScope = 'https://komga.demo.local';

ReadingHistorySnapshot _sampleSnapshot() {
  final today = DateTime(2026, 11, 20, 15, 30);
  final yesterday = DateTime(2026, 11, 19, 21, 10);
  final earlier = DateTime(2026, 11, 15, 19, 45);
  return ReadingHistorySnapshot(
    sessions: <ReadingSession>[
      ReadingSession(
        id: 1,
        scope: kLocalSourceKey,
        bookId: 'b_1',
        seriesId: 's_1',
        bookName: 'Delicious in Dungeon Vol. 4',
        startedAt: today,
        endedAt: today.add(const Duration(minutes: 18, seconds: 40)),
        durationMs: (18 * 60 + 40) * 1000,
        startPage: 12,
        endPage: 56,
        completed: false,
      ),
      ReadingSession(
        id: 2,
        scope: _remoteScope,
        bookId: 'b_2',
        seriesId: 's_2',
        bookName: 'Witch Hat Atelier Vol. 9',
        startedAt: today.subtract(const Duration(hours: 2)),
        endedAt: today
            .subtract(const Duration(hours: 2))
            .add(const Duration(minutes: 12, seconds: 15)),
        durationMs: (12 * 60 + 15) * 1000,
        startPage: 1,
        endPage: 34,
        completed: false,
      ),
      ReadingSession(
        id: 3,
        scope: kLocalSourceKey,
        bookId: 'b_3',
        seriesId: 's_3',
        bookName: 'Frieren Vol. 7',
        startedAt: yesterday,
        endedAt: yesterday.add(const Duration(minutes: 25, seconds: 5)),
        durationMs: (25 * 60 + 5) * 1000,
        startPage: 80,
        endPage: 192,
        completed: true,
      ),
      ReadingSession(
        id: 4,
        scope: kLocalSourceKey,
        bookId: 'b_removed',
        seriesId: 's_removed',
        bookName: 'Archived Draft Chapter 01',
        startedAt: yesterday.subtract(const Duration(hours: 3)),
        endedAt: yesterday
            .subtract(const Duration(hours: 3))
            .add(const Duration(minutes: 4, seconds: 20)),
        durationMs: (4 * 60 + 20) * 1000,
        startPage: 1,
        endPage: 14,
        completed: false,
      ),
      ReadingSession(
        id: 5,
        scope: _remoteScope,
        bookId: 'b_4',
        seriesId: 's_4',
        bookName: 'Yotsuba&! Vol. 15',
        startedAt: earlier,
        endedAt: earlier.add(const Duration(minutes: 9, seconds: 50)),
        durationMs: (9 * 60 + 50) * 1000,
        startPage: 40,
        endPage: 88,
        completed: false,
      ),
    ],
    removedIds: const <int>[4],
    removedBooks: const <({String scope, String bookId})>{
      (scope: kLocalSourceKey, bookId: 'b_removed'),
    },
  );
}

Future<void> _pumpHistory(
  WidgetTester tester, {
  required Size size,
  required ThemeData theme,
}) async {
  final c1 = _coverBytes('c1');
  final c2 = _coverBytes('c2');
  final c3 = _coverBytes('c3');
  final c4 = _coverBytes('c4');

  await pumpGoldenScreen(
    tester,
    size: size,
    theme: theme,
    precacheImages: <Uint8List>[c1, c2, c3, c4],
    overrides: <Override>[
      readingHistorySnapshotProvider.overrideWithValue(_sampleSnapshot()),
      bookCoverProvider((sourceKey: kLocalSourceKey, id: 'b_1'))
          .overrideWithValue(AsyncValue<Uint8List?>.data(c1)),
      bookCoverProvider((sourceKey: _remoteScope, id: 'b_2'))
          .overrideWithValue(AsyncValue<Uint8List?>.data(c2)),
      bookCoverProvider((sourceKey: kLocalSourceKey, id: 'b_3'))
          .overrideWithValue(AsyncValue<Uint8List?>.data(c3)),
      bookCoverProvider((sourceKey: _remoteScope, id: 'b_4'))
          .overrideWithValue(AsyncValue<Uint8List?>.data(c4)),
    ],
    screen: HistoryScreen(now: DateTime(2026, 11, 20, 18, 0)),
  );
}

void main() {
  setUpAll(loadAppFonts);

  testWidgets('history@phone_light', (WidgetTester tester) async {
    await _pumpHistory(
      tester,
      size: GoldenSizes.phone,
      theme: AppTheme.light(),
    );
    await expectGolden(tester, 'history@phone_light');
  });

  testWidgets('history@tablet_dark', (WidgetTester tester) async {
    await _pumpHistory(
      tester,
      size: GoldenSizes.tablet,
      theme: AppTheme.dark(),
    );
    await expectGolden(tester, 'history@tablet_dark');
  });

  testWidgets('history@eink', (WidgetTester tester) async {
    await _pumpHistory(tester, size: GoldenSizes.eink, theme: AppTheme.eink());
    await expectGolden(tester, 'history@eink');
  });
}
