import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:yomu/src/widgets/curl_sheets.dart';
import 'package:yomu/src/widgets/reader_page.dart';
import 'package:yomu/src/widgets/reader_page_turn_controller.dart';
import 'package:yomu/src/widgets/reader_palette.dart';
import 'package:yomu/src/widgets/reader_spread_frame.dart';
import 'package:yomu/src/widgets/reader_turn_layers.dart';
import 'package:yomu_reader/yomu_reader.dart';

import '../support/fake_reader.dart';
import '../support/test_source_overrides.dart';

void main() {
  testWidgets('ReaderSpreadStage 脱离宿主独立渲染静止跨页与翻页平移图层', (
    WidgetTester tester,
  ) async {
    final sheets = CurlSheets(onImageReady: (_) {});
    addTearDown(sheets.dispose);

    const viewport = SizeD(400, 600);
    final frame = buildSpreadFrame(
      spread: const <int>[0],
      viewport: viewport,
      dimensionsAt: (_) => (width: 400, height: 600),
      rightToLeft: false,
      fit: FitMode.contain,
      mode: ReadingMode.paged,
      doublePage: false,
      zoomFactor: 1,
      panX: 0,
      panY: 0,
      half: PageHalf.full,
    );
    final neighbour = buildSpreadFrame(
      spread: const <int>[1],
      viewport: viewport,
      dimensionsAt: (_) => (width: 400, height: 600),
      rightToLeft: false,
      fit: FitMode.contain,
      mode: ReadingMode.paged,
      doublePage: false,
      zoomFactor: 1,
      panX: 0,
      panY: 0,
      half: PageHalf.full,
    );
    const appearance = ReaderSpreadAppearance(
      sourceKey: kTestKomgaSourceKey,
      bookId: 'b1',
      palette: ReaderPalette.dark,
      trimBorders: false,
      rightToLeft: false,
    );

    final overrides = testSourceOverrides(reader: FakeReaderRepository());

    await tester.pumpWidget(
      ProviderScope(
        overrides: overrides,
        child: Directionality(
          textDirection: TextDirection.ltr,
          child: SizedBox(
            width: 400,
            height: 600,
            child: ReaderSpreadStage(
              appearance: appearance,
              frame: frame,
              neighbourFrame: neighbour,
              turn: PageTurnFrameState(
                isTurning: false,
                forward: true,
                progress: 0,
                plan: null,
                finger: (x: 0, y: 0),
                sheetMix: 1,
                backMix: 1,
                sheets: sheets,
              ),
            ),
          ),
        ),
      ),
    );
    expect(find.byType(ReaderPage), findsOneWidget);

    await tester.pumpWidget(
      ProviderScope(
        overrides: overrides,
        child: Directionality(
          textDirection: TextDirection.ltr,
          child: SizedBox(
            width: 400,
            height: 600,
            child: ReaderSpreadStage(
              appearance: appearance,
              frame: frame,
              neighbourFrame: neighbour,
              turn: PageTurnFrameState(
                isTurning: true,
                forward: true,
                progress: 0.5,
                plan: null,
                finger: (x: 0, y: 0),
                sheetMix: 1,
                backMix: 1,
                sheets: sheets,
              ),
            ),
          ),
        ),
      ),
    );
    expect(find.byType(ReaderPage), findsNWidgets(2));
    expect(find.byType(Transform), findsOneWidget);
  });
}
