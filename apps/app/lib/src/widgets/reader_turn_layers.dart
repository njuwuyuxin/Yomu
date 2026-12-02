import 'package:material_ui/material_ui.dart';
import 'package:yomu/src/widgets/page_curl.dart';
import 'package:yomu/src/widgets/reader_page.dart';
import 'package:yomu/src/widgets/reader_page_turn_controller.dart';
import 'package:yomu/src/widgets/reader_palette.dart';
import 'package:yomu/src/widgets/reader_spread_frame.dart';

/// 按 [SpreadFrame] 的各页宽度比例构建单页/双页水平排布行。
Widget buildReaderSpreadRow({
  required String bookId,
  required ReaderPalette palette,
  required bool trimBorders,
  required CurlSheets sheets,
  required SpreadFrame frame,
}) => Row(
  crossAxisAlignment: CrossAxisAlignment.stretch,
  children: <Widget>[
    for (final index in frame.order)
      Expanded(
        flex: frame.sizes[index]!,
        child: ReaderPage(
          bookId: bookId,
          pageIndex: index,
          palette: palette,
          decodedImage: sheets.imageFor(index),
          trimBorders: trimBorders,
          half: frame.half,
        ),
      ),
  ],
);

/// 将跨页内容框精确摆放到 [Stack] 对应矩形。
Positioned positionReaderSpreadFrame(SpreadFrame frame, Widget child) =>
    Positioned(
      left: frame.content.left,
      top: frame.content.top,
      width: frame.content.width,
      height: frame.content.height,
      child: child,
    );

/// 翻页过程中的视图图层构建（纯无状态构建函数，脱离 State 私有字段）：
/// 自下而上依次为垫底页（含宽页半幅裁切）、着色器卷页层（或回退平移层）。
List<Widget> buildReaderTurningLayers({
  required String bookId,
  required ReaderPalette palette,
  required bool trimBorders,
  required bool rightToLeft,
  required SpreadFrame frame,
  required SpreadFrame? neighbourFrame,
  required ReaderPageTurnController turn,
  required Widget Function(SpreadFrame frame) buildSpreadRow,
  required Positioned Function(SpreadFrame frame, Widget child) positionFrame,
}) {
  final plan = turn.plan;
  if (plan != null) {
    return <Widget>[
      for (final slot in plan.under)
        _underSlotWidget(
          bookId: bookId,
          palette: palette,
          trimBorders: trimBorders,
          sheets: turn.sheets,
          slot: slot,
        ),
      _curlLayer(
        plan: plan,
        palette: palette,
        rightToLeft: rightToLeft,
        turn: turn,
      ),
    ];
  }

  final mirrored = turn.forward ? !rightToLeft : rightToLeft;
  final dx = (mirrored ? -1 : 1) * frame.content.width * turn.progress;
  return <Widget>[
    if (neighbourFrame != null)
      positionFrame(neighbourFrame, buildSpreadRow(neighbourFrame)),
    positionFrame(
      frame,
      Transform.translate(offset: Offset(dx, 0), child: buildSpreadRow(frame)),
    ),
  ];
}

Widget _curlLayer({
  required CurlPlan plan,
  required ReaderPalette palette,
  required bool rightToLeft,
  required ReaderPageTurnController turn,
}) {
  final sheet = turn.sheets.imageFor(plan.sheetPage);
  final backPage = plan.backPage;
  final back = backPage == null ? null : turn.sheets.imageFor(backPage);
  if (sheet == null && back == null) return const SizedBox.shrink();
  final hasColdHingedFace =
      plan.motion.hinged &&
      (sheet == null ||
          turn.sheetMix < 1 ||
          (backPage != null && (back == null || turn.backMix < 1)));
  // 深色背景下若相邻屏仍在网络加载中，纸背/冷面使用贴合阅读区底色的哑光深灰纸面，
  // 避免整块纯白刺眼并在落地或渐显时产生突兀闪变。
  final paperColor = hasColdHingedFace && !palette.isLight
      ? Color.lerp(palette.background, const Color(0xFFFFFFFF), 0.12)
      : null;
  return Positioned.fill(
    child: IgnorePointer(
      child: CustomPaint(
        key: const Key('reader-curl-layer'),
        painter: PageCurlPainter(
          sheet: sheet,
          sheetRect: plan.sheetRect,
          sheetUvRect: plan.sheetUvRect,
          back: back,
          backRect: plan.backRect,
          backUvRect: plan.backUvRect,
          spineX: plan.spineX,
          hinged: plan.motion.hinged,
          sheetOpacity: turn.sheetMix,
          backOpacity: turn.backMix,
          paperColor: paperColor,
          frame: plan.motion.frame(turn.finger, mirrored: !rightToLeft),
        ),
      ),
    ),
  );
}

Widget _underSlotWidget({
  required String bookId,
  required ReaderPalette palette,
  required bool trimBorders,
  required CurlSheets sheets,
  required HalfSheet slot,
}) {
  final page = ReaderPage(
    bookId: bookId,
    pageIndex: slot.page,
    palette: palette,
    decodedImage: sheets.imageFor(slot.page),
    trimBorders: trimBorders,
  );
  if (slot.clip == slot.image) {
    return Positioned.fromRect(rect: slot.clip, child: page);
  }
  return Positioned.fromRect(
    rect: slot.clip,
    child: Stack(
      clipBehavior: Clip.hardEdge,
      children: <Widget>[
        Positioned(
          left: slot.image.left - slot.clip.left,
          top: slot.image.top - slot.clip.top,
          width: slot.image.width,
          height: slot.image.height,
          child: page,
        ),
      ],
    ),
  );
}
