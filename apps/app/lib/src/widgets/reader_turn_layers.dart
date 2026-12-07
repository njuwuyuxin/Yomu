import 'package:material_ui/material_ui.dart';
import 'package:yomu/src/widgets/page_curl.dart';
import 'package:yomu/src/widgets/reader_page.dart';
import 'package:yomu/src/widgets/reader_page_turn_controller.dart';
import 'package:yomu/src/widgets/reader_palette.dart';
import 'package:yomu/src/widgets/reader_spread_frame.dart';

/// 跨页画面的不可变视觉配置，供无状态渲染舞台与独立单测直接传入。
final class ReaderSpreadAppearance {
  const ReaderSpreadAppearance({
    required this.sourceKey,
    required this.bookId,
    required this.palette,
    required this.trimBorders,
    required this.rightToLeft,
  });

  final String sourceKey;
  final String bookId;
  final ReaderPalette palette;
  final bool trimBorders;
  final bool rightToLeft;
}

/// 跨页静止与翻页过程的无状态黑盒舞台组件（仅接收不可变快照，零宿主回调与可变控制器耦合）。
///
/// 静止时渲染单层跨页；翻页时按需拼装垫底页 + 卷页着色器层（或平移回退层）。
class ReaderSpreadStage extends StatelessWidget {
  const ReaderSpreadStage({
    required this.appearance,
    required this.frame,
    required this.turn,
    this.neighbourFrame,
    this.physicalIndexAt,
    super.key,
  });

  final ReaderSpreadAppearance appearance;
  final SpreadFrame frame;
  final SpreadFrame? neighbourFrame;
  final PageTurnFrameState turn;

  /// 虚拟页下标 → 0 基物理页下标；未提供时按恒等处理（不拆分的情形）。
  final int Function(int virtualIndex)? physicalIndexAt;

  @override
  Widget build(BuildContext context) {
    return Stack(
      children: turn.isTurning
          ? _buildTurningLayers()
          : <Widget>[_positionFrame(frame, _buildSpreadRow(frame))],
    );
  }

  int _physical(int virtualIndex) =>
      physicalIndexAt?.call(virtualIndex) ?? virtualIndex;

  List<Widget> _buildTurningLayers() {
    final plan = turn.plan;
    if (plan != null) {
      return <Widget>[
        for (final slot in plan.under) _underSlotWidget(slot),
        _curlLayer(plan),
      ];
    }

    final mirrored = turn.forward
        ? !appearance.rightToLeft
        : appearance.rightToLeft;
    final dx = (mirrored ? -1 : 1) * frame.content.width * turn.progress;
    final neighbour = neighbourFrame;
    return <Widget>[
      if (neighbour != null)
        _positionFrame(neighbour, _buildSpreadRow(neighbour)),
      _positionFrame(
        frame,
        Transform.translate(
          offset: Offset(dx, 0),
          child: _buildSpreadRow(frame),
        ),
      ),
    ];
  }

  Widget _buildSpreadRow(SpreadFrame targetFrame) => Row(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: <Widget>[
      for (final index in targetFrame.order)
        Expanded(
          flex: targetFrame.sizes[index]!,
          child: ReaderPage(
            sourceKey: appearance.sourceKey,
            bookId: appearance.bookId,
            pageIndex: _physical(index),
            virtualIndex: index,
            palette: appearance.palette,
            decodedImage: turn.sheets.imageFor(index),
            trimBorders: appearance.trimBorders,
            half: targetFrame.halfOf(index),
          ),
        ),
    ],
  );

  Positioned _positionFrame(SpreadFrame targetFrame, Widget child) =>
      Positioned(
        left: targetFrame.content.left,
        top: targetFrame.content.top,
        width: targetFrame.content.width,
        height: targetFrame.content.height,
        child: child,
      );

  Widget _curlLayer(CurlPlan plan) {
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
    final paperColor = hasColdHingedFace
        ? appearance.palette.coldPaperColor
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
            frame: plan.motion.frame(
              turn.finger,
              mirrored: !appearance.rightToLeft,
            ),
          ),
        ),
      ),
    );
  }

  /// 垫在卷页下面的页：`slot.clip` 是它露出的矩形，`slot.image` 是它的整张纹理
  /// （半幅页时是整张宽图的两倍宽），因此定位到 `clip` 并交给内层按纹理宽高铺开。
  Widget _underSlotWidget(HalfSheet slot) {
    final page = ReaderPage(
      sourceKey: appearance.sourceKey,
      bookId: appearance.bookId,
      pageIndex: _physical(slot.page),
      virtualIndex: slot.page,
      palette: appearance.palette,
      decodedImage: turn.sheets.imageFor(slot.page),
      trimBorders: appearance.trimBorders,
      half: slot.half,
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
}
