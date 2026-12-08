import 'dart:async';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:yomu/src/data/reader_prefs.dart';
import 'package:yomu/src/screens/reader_screen.dart';
import 'package:yomu/src/widgets/page_curl.dart';
import 'package:yomu/src/widgets/reader_page.dart';
import 'package:yomu/src/widgets/reader_paged_view.dart';
import 'package:yomu_domain/yomu_domain.dart';
import 'package:yomu_reader/yomu_reader.dart';

import 'support/fake_reader.dart';
import 'support/reader_harness.dart';

/// 20 页宽幅双半色书：每张物理宽图（400×300，w/h = 4/3 > 1.2）的左半与右半
/// 各自铺满唯一纯色，开启始终切分后恰好形成 40 页颜色互不相同的虚拟页，
/// 用于逐页像素级验证单页/双页正向与反向卷页无二次裁切黑块、无错页与落位闪烁。
class _WideTwoToneBook extends FakeReaderRepository {
  _WideTwoToneBook({this.wideCount = 20, this.omitInitialDimensions = false})
    : super(pageCount: wideCount);

  final int wideCount;
  final bool omitInitialDimensions;
  final Map<int, Uint8List> _pngs = <int, Uint8List>{};

  static ({int r, int g, int b}) colorFor(int physicalIndex, PageHalf half) {
    final slot = physicalIndex * 2 + (half == PageHalf.right ? 1 : 0);
    // 避开接近纯黑（背景色）的组合，保证任意半幅像素与黑底明确可区分。
    final r = 50 + (slot * 47) % 190;
    final g = 60 + (slot * 83) % 180;
    final b = 70 + (slot * 113) % 170;
    return (r: r, g: g, b: b);
  }

  Future<void> prepare() async {
    for (var i = 0; i < wideCount; i++) {
      final left = colorFor(i, PageHalf.left);
      final right = colorFor(i, PageHalf.right);
      final recorder = ui.PictureRecorder();
      final canvas = Canvas(recorder);
      canvas.drawRect(
        const Rect.fromLTWH(0, 0, 200, 300),
        Paint()..color = Color.fromARGB(255, left.r, left.g, left.b),
      );
      canvas.drawRect(
        const Rect.fromLTWH(200, 0, 200, 300),
        Paint()..color = Color.fromARGB(255, right.r, right.g, right.b),
      );
      final picture = recorder.endRecording();
      final image = await picture.toImage(400, 300);
      picture.dispose();
      final data = (await image.toByteData(format: ui.ImageByteFormat.png))!;
      _pngs[i + 1] = data.buffer.asUint8List();
      image.dispose();
    }
  }

  @override
  Future<List<PageInfo>> pages(String bookId) async => <PageInfo>[
    for (var i = 1; i <= wideCount; i++)
      PageInfo(
        number: i,
        width: omitInitialDimensions ? null : 400,
        height: omitInitialDimensions ? null : 300,
        mediaType: 'image/png',
      ),
  ];

  @override
  Uint8List? cachedPageImage(String bookId, int page) {
    final gate = pageGates[page];
    return gate != null && !gate.isCompleted ? null : _pngs[page];
  }

  @override
  Future<Uint8List> pageImage(String bookId, int page) async {
    pageImageCalls++;
    final gate = pageGates[page];
    if (gate != null) await gate.future;
    return _pngs[page]!;
  }
}

Book _wideBook(int pages, {int resumePage = 1}) => Book(
  id: 'b1',
  seriesId: 's1',
  name: 'Wide Split Volume',
  number: '1',
  pagesCount: pages,
  readProgress: resumePage > 1
      ? ReadProgress(
          page: resumePage,
          completed: false,
          lastModified: DateTime.utc(2026, 1, 1),
        )
      : null,
);

Future<void> _warmAllPages(_WideTwoToneBook repo) async {
  await PageCurlProgram.ensureLoaded();
  for (var p = 1; p <= repo.wideCount; p++) {
    final bytes = await repo.pageImage('b1', p);
    final decoded = await decodeThroughImageCache(bytes);
    decoded?.dispose();
  }
}

Future<({Uint8List rgba, int width})> _captureScreenRgba(
  WidgetTester tester,
) async {
  return (await tester.runAsync(() async {
    final boundary = tester.renderObject<RenderRepaintBoundary>(
      find
          .ancestor(
            of: find.byType(ReaderScreen),
            matching: find.byType(RepaintBoundary),
          )
          .first,
    );
    final image = await boundary.toImage();
    final width = image.width;
    final bytes = (await image.toByteData(format: ui.ImageByteFormat.rawRgba))!;
    image.dispose();
    return (rgba: bytes.buffer.asUint8List(), width: width);
  }))!;
}

void _expectPixelColor(
  ({Uint8List rgba, int width}) frame, {
  required Offset point,
  required ({int r, int g, int b}) expected,
  required String reason,
}) {
  final idx = (point.dy.round() * frame.width + point.dx.round()) * 4;
  expect(frame.rgba[idx], closeTo(expected.r, 4), reason: '$reason (R)');
  expect(frame.rgba[idx + 1], closeTo(expected.g, 4), reason: '$reason (G)');
  expect(frame.rgba[idx + 2], closeTo(expected.b, 4), reason: '$reason (B)');
}

/// 允许卷页软阴影对底层像素做轻微等比压暗（排除纯黑裁切块或错页色）。
void _expectShadedPixelColor(
  ({Uint8List rgba, int width}) frame, {
  required Offset point,
  required ({int r, int g, int b}) expected,
  required String reason,
  double minBrightness = 0.55,
}) {
  final idx = (point.dy.round() * frame.width + point.dx.round()) * 4;
  final r = frame.rgba[idx];
  final g = frame.rgba[idx + 1];
  final b = frame.rgba[idx + 2];
  expect(
    r,
    inInclusiveRange((expected.r * minBrightness).floor(), expected.r + 4),
    reason: '$reason (R: actual=$r expected=${expected.r})',
  );
  expect(
    g,
    inInclusiveRange((expected.g * minBrightness).floor(), expected.g + 4),
    reason: '$reason (G: actual=$g expected=${expected.g})',
  );
  expect(
    b,
    inInclusiveRange((expected.b * minBrightness).floor(), expected.b + 4),
    reason: '$reason (B: actual=$b expected=${expected.b})',
  );
}

void main() {
  testWidgets('20 页宽图始终切分为 40 页虚拟页（LTR 单页模式）：全书 1↔40 往返单页卷页无二次裁切与闪烁', (
    WidgetTester tester,
  ) async {
    final repo = _WideTwoToneBook(wideCount: 20);
    await tester.runAsync(() async {
      await repo.prepare();
      await _warmAllPages(repo);
    });

    await pumpReader(
      tester,
      repository: repo,
      book: _wideBook(20),
      direction: ReadingDirection.leftToRight,
      viewSize: const Size(400 * 3, 600 * 3),
      initialPrefs: const ReaderPrefs(
        global: ReaderConfig(
          mode: ReaderModeChoice.single,
          direction: ReaderDirectionChoice.leftToRight,
          splitWidePages: WidePageSplitMode.force,
          pageTurn: ReaderPageTurnChoice.curl,
        ),
      ),
    );
    expect(find.text('1 / 40'), findsOneWidget);

    // 关闭顶栏/底栏遮挡，让整块页面像素直接暴露给采样断言。
    await tapMiddle(tester);

    final pagedState = tester.state<ReaderPagedViewState>(
      find.byType(ReaderPagedView),
    );
    ({int r, int g, int b}) colorForVirtual(int v) => _WideTwoToneBook.colorFor(
      v ~/ 2,
      v.isEven ? PageHalf.left : PageHalf.right,
    );

    final pageRect = tester.getRect(find.byType(ReaderPage));
    expect(pageRect.width, closeTo(400, 1));
    expect(pageRect.height, closeTo(600, 1));

    final sampleSteps = <int>{0, 1, 2, 18, 19, 20, 38};

    // 正向翻遍全部 39 次：虚拟页 1 → 40。
    for (var v = 0; v < 39; v++) {
      pagedState.turn(1);
      await tester.pump();
      expect(
        pagedState.debugCurling,
        isTrue,
        reason: '虚拟页 ${v + 1}→${v + 2} 必须走单页卷页动画，与普通 40 页单页书一致',
      );
      expect(pagedState.debugHinged, isFalse, reason: '单页模式不应触发双页书脊铰接');
      expect(find.byKey(const Key('reader-curl-layer')), findsOneWidget);

      // 翻页中途检查底层半幅页几何与像素：不得出现 2 倍宽硬裁切导致的半边纯黑。
      await tester.pump(const Duration(milliseconds: 220));
      expect(
        tester.getRect(find.byType(ReaderPage)),
        pageRect,
        reason: '虚拟页 ${v + 1}→${v + 2} 卷页底层必须与静止帧完全重合',
      );
      if (sampleSteps.contains(v)) {
        final mid = await _captureScreenRgba(tester);
        // LTR 从右下角向左掀起，右下区域已完全露出下一虚拟页，必须呈现下一半页色彩（含卷页软影）而非黑块。
        _expectShadedPixelColor(
          mid,
          point: Offset(pageRect.right - 20, pageRect.bottom - 20),
          expected: colorForVirtual(v + 1),
          reason: '正向翻页 ${v + 1}→${v + 2} 中途右下露出区应为下一半页颜色',
        );
      }

      // 在冷 ImageCache 下验证落位交接首帧：借用 CurlSheets 物理页句柄，左右四分点零闪黑。
      if (sampleSteps.contains(v)) {
        PaintingBinding.instance.imageCache.clear();
        PaintingBinding.instance.imageCache.clearLiveImages();
      }
      await tester.pump(const Duration(milliseconds: 300));
      expect(pagedState.isTurning, isFalse);

      final landedPage = tester.widget<ReaderPage>(find.byType(ReaderPage));
      expect(landedPage.pageIndex, (v + 1) ~/ 2);
      expect(landedPage.half, (v + 1).isEven ? PageHalf.left : PageHalf.right);

      if (sampleSteps.contains(v)) {
        final landed = await _captureScreenRgba(tester);
        final expected = colorForVirtual(v + 1);
        _expectPixelColor(
          landed,
          point: Offset(
            pageRect.left + pageRect.width * 0.25,
            pageRect.center.dy,
          ),
          expected: expected,
          reason: '正向落位第 ${v + 2}/40 页左四分点冷交接零闪黑',
        );
        _expectPixelColor(
          landed,
          point: Offset(
            pageRect.left + pageRect.width * 0.75,
            pageRect.center.dy,
          ),
          expected: expected,
          reason: '正向落位第 ${v + 2}/40 页右四分点冷交接零闪黑',
        );
        await tester.runAsync(() => _warmAllPages(repo));
      }
    }

    expect(tester.widget<ReaderPage>(find.byType(ReaderPage)).pageIndex, 19);
    expect(
      tester.widget<ReaderPage>(find.byType(ReaderPage)).half,
      PageHalf.right,
    );

    // 反向翻遍全部 39 次：虚拟页 40 → 1。
    final backSampleSteps = <int>{39, 38, 20, 19, 2, 1};
    for (var v = 39; v > 0; v--) {
      pagedState.turn(-1);
      await tester.pump();
      expect(
        pagedState.debugCurling,
        isTrue,
        reason: '反向虚拟页 ${v + 1}→$v 必须走单页卷页动画',
      );
      expect(pagedState.debugHinged, isFalse);
      expect(find.byKey(const Key('reader-curl-layer')), findsOneWidget);

      // 反向起手第一帧：当前页作为 under 垫底，左右两侧都必须保持当前半页完整色彩（不能瞬间半黑偏移）。
      expect(
        tester.getRect(find.byType(ReaderPage)),
        pageRect,
        reason: '反向虚拟页 ${v + 1}→$v 起手底层矩形必须与静止帧严格一致',
      );
      if (backSampleSteps.contains(v)) {
        final start = await _captureScreenRgba(tester);
        final currentExpected = colorForVirtual(v);
        _expectShadedPixelColor(
          start,
          point: Offset(
            pageRect.left + pageRect.width * 0.25,
            pageRect.center.dy,
          ),
          expected: currentExpected,
          minBrightness: 0.9,
          reason: '反向翻页 ${v + 1}→$v 起手首帧左四分点不得半黑偏移',
        );
        _expectShadedPixelColor(
          start,
          point: Offset(
            pageRect.left + pageRect.width * 0.75,
            pageRect.center.dy,
          ),
          expected: currentExpected,
          minBrightness: 0.9,
          reason: '反向翻页 ${v + 1}→$v 起手首帧右四分点不得半黑偏移',
        );
      }

      await tester.pump(const Duration(milliseconds: 520));
      expect(pagedState.isTurning, isFalse);

      final landedPage = tester.widget<ReaderPage>(find.byType(ReaderPage));
      expect(landedPage.pageIndex, (v - 1) ~/ 2);
      expect(landedPage.half, (v - 1).isEven ? PageHalf.left : PageHalf.right);
    }

    // 回到第 1 / 40 页（物理第 1 页左半），展开顶栏核对页码文案 `1 / 40`。
    await tapMiddle(tester);
    expect(find.text('1 / 40'), findsOneWidget);
  });

  testWidgets('20 页宽图始终切分为 40 页虚拟页（RTL 单页模式）：先右后左正向/反向卷页像素严格对齐', (
    WidgetTester tester,
  ) async {
    final repo = _WideTwoToneBook(wideCount: 20);
    await tester.runAsync(() async {
      await repo.prepare();
      await _warmAllPages(repo);
    });

    await pumpReader(
      tester,
      repository: repo,
      book: _wideBook(20),
      direction: ReadingDirection.rightToLeft,
      viewSize: const Size(400 * 3, 600 * 3),
      initialPrefs: const ReaderPrefs(
        global: ReaderConfig(
          mode: ReaderModeChoice.single,
          direction: ReaderDirectionChoice.rightToLeft,
          splitWidePages: WidePageSplitMode.force,
          pageTurn: ReaderPageTurnChoice.curl,
        ),
      ),
    );
    expect(find.text('1 / 40'), findsOneWidget);
    await tapMiddle(tester);

    final pagedState = tester.state<ReaderPagedViewState>(
      find.byType(ReaderPagedView),
    );
    final pageRect = tester.getRect(find.byType(ReaderPage));

    // RTL：虚拟 0 = 物理 0 右半，虚拟 1 = 物理 0 左半，虚拟 2 = 物理 1 右半。
    pagedState.turn(1);
    await tester.pump();
    expect(pagedState.debugCurling, isTrue);
    expect(pagedState.debugHinged, isFalse);
    await tester.pump(const Duration(milliseconds: 220));
    final mid = await _captureScreenRgba(tester);
    _expectShadedPixelColor(
      mid,
      point: Offset(pageRect.left + 20, pageRect.bottom - 20),
      expected: _WideTwoToneBook.colorFor(0, PageHalf.left),
      reason: 'RTL 正向 1→2 掀开左下角应完整露出物理 0 左半色',
    );

    await tester.pump(const Duration(milliseconds: 300));
    expect(
      tester.widget<ReaderPage>(find.byType(ReaderPage)).half,
      PageHalf.left,
    );

    pagedState.turn(1);
    await tester.pump();
    expect(pagedState.debugCurling, isTrue);
    await tester.pump(const Duration(milliseconds: 520));
    expect(tester.widget<ReaderPage>(find.byType(ReaderPage)).pageIndex, 1);
    expect(
      tester.widget<ReaderPage>(find.byType(ReaderPage)).half,
      PageHalf.right,
    );

    pagedState.turn(-1);
    await tester.pump();
    expect(pagedState.debugCurling, isTrue);
    final backStart = await _captureScreenRgba(tester);
    _expectShadedPixelColor(
      backStart,
      point: Offset(pageRect.left + pageRect.width * 0.25, pageRect.center.dy),
      expected: _WideTwoToneBook.colorFor(1, PageHalf.right),
      minBrightness: 0.9,
      reason: 'RTL 反向起手左四分点保持物理 1 右半色',
    );
    _expectShadedPixelColor(
      backStart,
      point: Offset(pageRect.left + pageRect.width * 0.75, pageRect.center.dy),
      expected: _WideTwoToneBook.colorFor(1, PageHalf.right),
      minBrightness: 0.9,
      reason: 'RTL 反向起手右四分点保持物理 1 右半色',
    );
    await tester.pump(const Duration(milliseconds: 520));
    expect(tester.widget<ReaderPage>(find.byType(ReaderPage)).pageIndex, 0);
    expect(
      tester.widget<ReaderPage>(find.byType(ReaderPage)).half,
      PageHalf.left,
    );
  });

  testWidgets('双页模式切分宽页：铰接卷页期间静止半页与底层露出半页像素完整，无半黑偏移', (
    WidgetTester tester,
  ) async {
    final repo = _WideTwoToneBook(wideCount: 4);
    await tester.runAsync(() async {
      await repo.prepare();
      await _warmAllPages(repo);
    });

    await pumpReader(
      tester,
      repository: repo,
      book: _wideBook(4, resumePage: 2),
      direction: ReadingDirection.rightToLeft,
      viewSize: const Size(800 * 3, 600 * 3),
      initialPrefs: const ReaderPrefs(
        global: ReaderConfig(
          mode: ReaderModeChoice.double,
          direction: ReaderDirectionChoice.rightToLeft,
          splitWidePages: WidePageSplitMode.always,
          pageTurn: ReaderPageTurnChoice.curl,
        ),
      ),
    );
    await tapMiddle(tester);

    final pagedState = tester.state<ReaderPagedViewState>(
      find.byType(ReaderPagedView),
    );
    pagedState.turn(1);
    await tester.pump();
    expect(pagedState.debugCurling, isTrue);
    expect(pagedState.debugHinged, isTrue);

    await tester.pump(const Duration(milliseconds: 60));
    final underPages = tester
        .widgetList<ReaderPage>(find.byType(ReaderPage))
        .toList();
    expect(underPages.length, 2);
    final rightRect = tester.getRect(find.byWidget(underPages.last));
    final stayColor = _WideTwoToneBook.colorFor(
      underPages.last.pageIndex,
      underPages.last.half,
    );
    final frame = await _captureScreenRgba(tester);
    _expectPixelColor(
      frame,
      point: Offset(
        rightRect.left + rightRect.width * 0.25,
        rightRect.center.dy,
      ),
      expected: stayColor,
      reason: '双页卷页静止半页左四分点不得半黑偏移',
    );
    _expectPixelColor(
      frame,
      point: Offset(
        rightRect.left + rightRect.width * 0.75,
        rightRect.center.dy,
      ),
      expected: stayColor,
      reason: '双页卷页静止半页右四分点不得半黑偏移',
    );

    await tester.pump(const Duration(milliseconds: 500));
    expect(pagedState.isTurning, isFalse);
  });

  testWidgets('翻页途中前序页补测宽页尺寸并顺移虚拟页下标时，不中断进行中的卷页动画也不错页', (
    WidgetTester tester,
  ) async {
    final repo = _WideTwoToneBook(wideCount: 6, omitInitialDimensions: true);
    repo.pageGates[1] = Completer<void>();
    repo.pageGates[2] = Completer<void>();
    await tester.runAsync(() async {
      await repo.prepare();
      await PageCurlProgram.ensureLoaded();
      for (var p = 3; p <= 6; p++) {
        final bytes = await repo.pageImage('b1', p);
        final decoded = await decodeThroughImageCache(bytes);
        decoded?.dispose();
      }
    });

    await pumpReader(
      tester,
      repository: repo,
      book: _wideBook(6, resumePage: 3),
      direction: ReadingDirection.leftToRight,
      viewSize: const Size(400 * 3, 600 * 3),
      initialPrefs: const ReaderPrefs(
        global: ReaderConfig(
          mode: ReaderModeChoice.single,
          direction: ReaderDirectionChoice.leftToRight,
          splitWidePages: WidePageSplitMode.always,
          pageTurn: ReaderPageTurnChoice.curl,
        ),
      ),
    );

    final pagedState = tester.state<ReaderPagedViewState>(
      find.byType(ReaderPagedView),
    );
    expect(tester.widget<ReaderPage>(find.byType(ReaderPage)).pageIndex, 2);
    expect(
      tester.widget<ReaderPage>(find.byType(ReaderPage)).half,
      PageHalf.left,
    );

    pagedState.turn(1);
    await tester.pump();
    expect(pagedState.isTurning, isTrue);
    expect(pagedState.debugCurling, isTrue);

    repo.pageGates[1]!.complete();
    repo.pageGates[2]!.complete();
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 50)),
    );
    await tester.pump(const Duration(milliseconds: 120));

    expect(pagedState.isTurning, isTrue, reason: '前序页尺寸补测不得中途打断翻页动画');
    expect(pagedState.debugCurling, isTrue);

    await tester.pump(const Duration(milliseconds: 420));
    expect(pagedState.isTurning, isFalse);
    final landed = tester.widget<ReaderPage>(find.byType(ReaderPage));
    expect(landed.pageIndex, 2);
    expect(landed.half, PageHalf.right);
  });
}
