import 'package:flutter/gestures.dart' show kLongPressTimeout;
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:yomu/src/data/reader_prefs.dart';

import 'support/fake_reader.dart';
import 'support/reader_harness.dart';

/// 长按放大镜：按住以按下点为中心放大、拖动跟手、松手复原。
///
/// 放大后按下的那一点会**送到屏幕中央**（手指还停在原处，不会挡住要看的细节），
/// 所以断言的是"原来按着的那块画面现在在视口正中"，而不是"画面停在手指下面"。
void main() {
  /// 长按超过识别阈值，返回仍在按着的手势（放大动画已起手，第一帧进度为 0）。
  Future<TestGesture> holdAt(WidgetTester tester, Offset at) async {
    final gesture = await tester.startGesture(at);
    await tester.pump(kLongPressTimeout + const Duration(milliseconds: 10));
    await tester.pump();
    return gesture;
  }

  /// 走完 150ms 的放大过渡。
  Future<void> settleZoomIn(WidgetTester tester) =>
      tester.pump(const Duration(milliseconds: 200));

  Rect imageRect(WidgetTester tester, [int index = 0]) =>
      tester.getRect(find.byKey(Key('reader-image-$index')));

  testWidgets('长按放大到 2.5 倍，并把按下的那一点送到屏幕中央', (WidgetTester tester) async {
    await pumpReader(tester, book: demoReaderBook());
    final viewport = tester.getRect(find.byKey(const Key('reader-tap-layer')));
    final before = imageRect(tester);
    final press = Offset(
      before.left + before.width * 0.77,
      before.top + before.height * 0.46,
    );

    final gesture = await holdAt(tester, press);
    await settleZoomIn(tester);

    final after = imageRect(tester);
    expect(after.width, closeTo(before.width * 2.5, 4), reason: '整页放大 2.5 倍');
    expect(after.height, closeTo(before.height * 2.5, 4));
    expect(
      after.left + (press.dx - before.left) * 2.5,
      closeTo(viewport.center.dx, 1),
      reason: '原来按着的那块画面现在在视口正中（横向）',
    );
    expect(
      after.top + (press.dy - before.top) * 2.5,
      closeTo(viewport.center.dy, 1),
      reason: '原来按着的那块画面现在在视口正中（纵向）',
    );
    expect(find.text('1 / 3'), findsOneWidget, reason: '长按不是翻页');

    await gesture.up();
    await tester.pumpAndSettle();
  });

  testWidgets('放大与缩小都是短过渡，不跳变', (WidgetTester tester) async {
    await pumpReader(tester, book: demoReaderBook());
    final viewport = tester.getRect(find.byKey(const Key('reader-tap-layer')));
    final before = imageRect(tester);

    final gesture = await holdAt(tester, viewport.center);
    expect(
      imageRect(tester).width,
      closeTo(before.width, 0.5),
      reason: '长按刚识别：过渡从 0 开始，不是直接跳到放大',
    );
    await tester.pump(const Duration(milliseconds: 50));
    final growing = imageRect(tester);
    expect(growing.width, greaterThan(before.width + 1));
    expect(growing.width, lessThan(before.width * 2.5 - 1));
    await settleZoomIn(tester);
    final zoomed = imageRect(tester);
    expect(zoomed.width, closeTo(before.width * 2.5, 4));

    await gesture.up();
    await tester.pump();
    expect(
      imageRect(tester).width,
      closeTo(zoomed.width, 0.5),
      reason: '松手刚识别：还原同样从 0 开始',
    );
    await tester.pump(const Duration(milliseconds: 50));
    final shrinking = imageRect(tester);
    expect(shrinking.width, lessThan(zoomed.width - 1));
    expect(shrinking.width, greaterThan(before.width + 1));
    await tester.pump(const Duration(milliseconds: 120));
    expect(imageRect(tester), before, reason: '松手后回到原来的尺寸与位置');
  });

  testWidgets('按住期间拖动：图片 1:1 跟手', (WidgetTester tester) async {
    await pumpReader(tester, book: demoReaderBook());
    final before = imageRect(tester);
    final press = Offset(
      before.left + before.width * 0.77,
      before.top + before.height * 0.46,
    );

    final gesture = await holdAt(tester, press);
    await settleZoomIn(tester);
    final zoomed = imageRect(tester);

    await gesture.moveBy(const Offset(80, 60));
    await tester.pump();
    final moved = imageRect(tester);
    expect(
      moved.left - zoomed.left,
      closeTo(80, 0.5),
      reason: '手指往右 80，图片跟 80',
    );
    expect(moved.top - zoomed.top, closeTo(60, 0.5), reason: '手指往下 60，图片跟 60');
    expect(moved.width, closeTo(zoomed.width, 0.5), reason: '拖动不改变倍数');

    await gesture.moveBy(const Offset(-30, -20));
    await tester.pump();
    final back = imageRect(tester);
    expect(back.left - zoomed.left, closeTo(50, 0.5));
    expect(back.top - zoomed.top, closeTo(40, 0.5));
    expect(find.text('1 / 3'), findsOneWidget, reason: '放大镜里拖动不是翻页');

    await gesture.up();
    await tester.pumpAndSettle();
    expect(imageRect(tester), before);
  });

  testWidgets('拖到边缘不露白边，往回拖立刻跟手（没有死区）', (WidgetTester tester) async {
    await pumpReader(tester, book: demoReaderBook());
    final viewport = tester.getRect(find.byKey(const Key('reader-tap-layer')));

    final gesture = await holdAt(tester, viewport.center);
    await settleZoomIn(tester);

    await gesture.moveBy(const Offset(2000, 0));
    await tester.pump();
    expect(
      imageRect(tester).left,
      closeTo(viewport.left, 0.5),
      reason: '内容左边缘贴住视口左边，不露出白边',
    );

    await gesture.moveBy(const Offset(-100, 0));
    await tester.pump();
    expect(
      imageRect(tester).left,
      closeTo(viewport.left - 100, 0.5),
      reason: '往回拖 100 立刻跟 100，没有"先拖回 1900 才有反应"的死区',
    );

    await gesture.up();
    await tester.pumpAndSettle();
  });

  testWidgets('松手复原，且不触发翻页 / 不切 chrome', (WidgetTester tester) async {
    await pumpReader(tester, book: demoReaderBook());
    final viewport = tester.getRect(find.byKey(const Key('reader-tap-layer')));
    final before = imageRect(tester);
    expect(find.byTooltip('Close'), findsOneWidget);

    // 故意按在右侧翻页区：松手若还被当作点击，就会翻到下一页。
    final gesture = await holdAt(
      tester,
      Offset(viewport.right - viewport.width * 0.08, viewport.center.dy),
    );
    await settleZoomIn(tester);
    expect(imageRect(tester).width, greaterThan(before.width * 2));

    await gesture.up();
    await tester.pumpAndSettle();

    expect(imageRect(tester), before, reason: '回到原来的尺寸与位置');
    expect(find.text('1 / 3'), findsOneWidget, reason: '长按松手不翻页');
    expect(find.byTooltip('Close'), findsOneWidget, reason: '长按松手不切 chrome');
  });

  testWidgets('已双击放大时长按：倍数不变只换中心，松手回到双击后的状态', (WidgetTester tester) async {
    await pumpReader(tester, book: demoReaderBook());
    final viewport = tester.getRect(find.byKey(const Key('reader-tap-layer')));
    await doubleTapMiddle(tester);
    final zoomed = imageRect(tester);
    final press = Offset(
      viewport.left + viewport.width * 0.75,
      viewport.top + viewport.height * 0.35,
    );

    final gesture = await holdAt(tester, press);
    await settleZoomIn(tester);
    final held = imageRect(tester);

    expect(held.width, closeTo(zoomed.width, 1), reason: '已经是 2.5 倍：不再变大');
    expect(
      held.left + (press.dx - zoomed.left),
      closeTo(viewport.center.dx, 1),
      reason: '按下点被送到视口中心',
    );
    expect(held.top + (press.dy - zoomed.top), closeTo(viewport.center.dy, 1));

    await gesture.up();
    await tester.pumpAndSettle();
    expect(imageRect(tester), zoomed, reason: '回到双击放大后的状态，而不是缩回 1 倍');
  });

  testWidgets('双页模式：长按右页，按下点同样送到屏幕中央', (WidgetTester tester) async {
    await pumpReader(
      tester,
      book: demoReaderBook(),
      initialPrefs: const ReaderPrefs(
        global: ReaderConfig(mode: ReaderModeChoice.double),
      ),
    );
    await tapRight(tester);
    expect(find.text('2–3 / 3'), findsOneWidget);
    final viewport = tester.getRect(find.byKey(const Key('reader-tap-layer')));
    final before = imageRect(tester, 2);
    final press = before.center;

    final gesture = await holdAt(tester, press);
    await settleZoomIn(tester);
    final after = imageRect(tester, 2);

    expect(after.width, closeTo(before.width * 2.5, 4));
    expect(
      after.left + (press.dx - before.left) * 2.5,
      closeTo(viewport.center.dx, 1),
    );
    expect(find.text('2–3 / 3'), findsOneWidget, reason: '长按不是翻页');

    await gesture.up();
    await tester.pumpAndSettle();
    expect(imageRect(tester, 2), before);
  });

  testWidgets('按住期间第二根手指不翻页、不改倍数，松手后也不跳', (WidgetTester tester) async {
    await pumpReader(tester, book: demoReaderBook());
    final viewport = tester.getRect(find.byKey(const Key('reader-tap-layer')));
    final before = imageRect(tester);

    final hold = await holdAt(tester, viewport.center);
    await settleZoomIn(tester);
    final zoomed = imageRect(tester);

    final second = await tester.startGesture(
      viewport.center + const Offset(60, 0),
      pointer: 2,
    );
    await second.moveBy(const Offset(-200, 0));
    await tester.pump();
    expect(imageRect(tester).width, closeTo(zoomed.width, 1), reason: '倍数不变');
    expect(find.text('1 / 3'), findsOneWidget, reason: '第二根手指不翻页');

    await hold.up();
    await tester.pumpAndSettle();
    expect(imageRect(tester), before, reason: '第一根手指松手就复原');

    await second.moveBy(const Offset(-200, 0));
    await second.up();
    await tester.pumpAndSettle();
    expect(imageRect(tester), before, reason: '第二根手指整段被忽略，不会拿旧快照跳一下');
    expect(find.text('1 / 3'), findsOneWidget);
  });

  testWidgets('墨水屏 / 减少动态效果：直接到位，不跑过渡帧', (WidgetTester tester) async {
    await pumpReader(tester, book: demoReaderBook(), forceEink: true);
    final viewport = tester.getRect(find.byKey(const Key('reader-tap-layer')));
    final before = imageRect(tester);

    final gesture = await holdAt(tester, viewport.center);
    await tester.pump();
    expect(imageRect(tester).width, closeTo(before.width * 2.5, 4));

    await gesture.up();
    await tester.pump();
    expect(imageRect(tester), before);
  });

  testWidgets('还原动画没跑完就又按住：松手仍然回到最初的尺寸', (WidgetTester tester) async {
    await pumpReader(tester, book: demoReaderBook());
    final viewport = tester.getRect(find.byKey(const Key('reader-tap-layer')));
    final before = imageRect(tester);

    final first = await holdAt(tester, viewport.center);
    await settleZoomIn(tester);
    await first.up();
    // 还原刚跑到一半（此刻约 1.4 倍），马上又按住。
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
    expect(imageRect(tester).width, greaterThan(before.width * 1.2));

    final second = await holdAt(tester, viewport.center);
    await settleZoomIn(tester);
    expect(imageRect(tester).width, closeTo(before.width * 2.5, 4));
    await second.up();
    await tester.pumpAndSettle();

    expect(imageRect(tester), before, reason: '不是停在半路的 1.4 倍');
  });

  testWidgets('还原动画没跑完就轻点翻页：落回原尺寸并正常翻页', (WidgetTester tester) async {
    await pumpReader(tester, book: demoReaderBook());
    final viewport = tester.getRect(find.byKey(const Key('reader-tap-layer')));

    final gesture = await holdAt(tester, viewport.center);
    await settleZoomIn(tester);
    await gesture.up();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 20));

    // 还原才跑了 20ms 就点右侧翻页区。
    await tester.tapAt(
      Offset(viewport.right - viewport.width * 0.05, viewport.center.dy),
    );
    await tester.pumpAndSettle();

    expect(find.text('2 / 3'), findsOneWidget, reason: '不会卡在半路放大状态不翻页');
    expect(imageRect(tester, 1).width, lessThan(420), reason: '已经落回原尺寸');
  });

  testWidgets('双击弹簧没跑完就按住：松手回到双击放大后的状态', (WidgetTester tester) async {
    await pumpReader(tester, book: demoReaderBook());
    final viewport = tester.getRect(find.byKey(const Key('reader-tap-layer')));
    final before = imageRect(tester);

    await tester.tapAt(viewport.center);
    await tester.pump(const Duration(milliseconds: 50));
    await tester.tapAt(viewport.center);
    // 弹簧才跑了一小段就按住别处。
    await tester.pump(const Duration(milliseconds: 30));
    final gesture = await holdAt(
      tester,
      Offset(viewport.left + viewport.width * 0.75, viewport.center.dy),
    );
    await settleZoomIn(tester);
    await gesture.up();
    await tester.pumpAndSettle();

    final after = imageRect(tester);
    expect(
      after.width,
      closeTo(before.width * 2.5, 4),
      reason: '回到双击要去的 2.5 倍',
    );
    expect(
      after.left,
      closeTo(-before.width * 0.75, 8),
      reason: '回到双击点的锚定位置，而不是半路的状态',
    );
  });

  testWidgets('已经拖成跟手翻页后按住不动：不会再变成长按放大', (WidgetTester tester) async {
    await pumpReader(tester, book: demoReaderBook());
    final viewport = tester.getRect(find.byKey(const Key('reader-tap-layer')));
    final before = imageRect(tester);

    final gesture = await tester.startGesture(viewport.center);
    // 16px：超过跟手翻页的 14px 阈值、但还没到长按的 18px 容差。
    await gesture.moveBy(const Offset(-16, 0));
    await tester.pump(kLongPressTimeout + const Duration(milliseconds: 10));
    await tester.pump();

    expect(imageRect(tester).width, closeTo(before.width, 0.5), reason: '没有放大');
    await gesture.up();
    await tester.pumpAndSettle();
    expect(find.text('1 / 3'), findsOneWidget, reason: '只滑了一点点，回弹不翻页');
  });

  testWidgets('按住不到长按阈值就松手：仍然是一次普通点击', (WidgetTester tester) async {
    await pumpReader(tester, book: demoReaderBook());
    final viewport = tester.getRect(find.byKey(const Key('reader-tap-layer')));

    final gesture = await tester.startGesture(
      Offset(viewport.right - viewport.width * 0.05, viewport.center.dy),
    );
    await tester.pump(const Duration(milliseconds: 300));
    await gesture.up();
    await tester.pumpAndSettle();

    expect(find.text('2 / 3'), findsOneWidget, reason: '没到长按阈值：按翻页点击处理');
    expect(imageRect(tester, 1).width, lessThan(420), reason: '没有放大');
  });
}
