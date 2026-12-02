import 'package:flutter/gestures.dart' show kDoubleTapTimeout;
import 'package:flutter_test/flutter_test.dart';
import 'package:yomu/src/widgets/reader_spread_frame.dart';
import 'package:yomu/src/widgets/reader_tap_dispatch.dart';
import 'package:yomu_reader/yomu_reader.dart';

void main() {
  group('SpreadFrame 与 CurlPlan 纯几何计算', () {
    test('双页 RTL 与宽页跨页图之间生成书脊铰接卷页计划，单双页切换返回 null', () {
      const viewport = SizeD(1000, 800);
      ({int width, int height}) dims(int i) =>
          i == 2 ? (width: 1600, height: 1000) : (width: 800, height: 1200);

      final doubleSpread = buildSpreadFrame(
        spread: const <int>[0, 1],
        viewport: viewport,
        dimensionsAt: dims,
        rightToLeft: true,
        fit: FitMode.contain,
        mode: ReadingMode.doublePage,
        doublePage: true,
        zoomFactor: 1,
        panX: 0,
        panY: 0,
        half: PageHalf.full,
      );
      final wideSolo = buildSpreadFrame(
        spread: const <int>[2],
        viewport: viewport,
        dimensionsAt: dims,
        rightToLeft: true,
        fit: FitMode.contain,
        mode: ReadingMode.doublePage,
        doublePage: true,
        zoomFactor: 1,
        panX: 0,
        panY: 0,
        half: PageHalf.full,
      );
      final coverSolo = buildSpreadFrame(
        spread: const <int>[0],
        viewport: viewport,
        dimensionsAt: dims,
        rightToLeft: true,
        fit: FitMode.contain,
        mode: ReadingMode.doublePage,
        doublePage: true,
        zoomFactor: 1,
        panX: 0,
        panY: 0,
        half: PageHalf.full,
      );

      expect(doubleSpread.openBookHalves, isNotNull);
      expect(wideSolo.wideSolo, isTrue);
      expect(wideSolo.openBookHalves, isNotNull);
      expect(coverSolo.openBookHalves, isNull);

      final hinged = CurlPlan.between(
        before: doubleSpread,
        after: wideSolo,
        forward: true,
        rightToLeft: true,
        viewportWidth: viewport.width,
      );
      expect(hinged, isNotNull);
      expect(hinged!.motion.hinged, isTrue);
      expect(hinged.sheetPage, 1);
      expect(hinged.backPage, 2);

      // 封面单页 ↔ 摊开双页宽度跳变，应优雅返回 null 回退平移
      final singleToDouble = CurlPlan.between(
        before: coverSolo,
        after: doubleSpread,
        forward: true,
        rightToLeft: true,
        viewportWidth: viewport.width,
      );
      expect(singleToDouble, isNull);
    });
  });

  group('ReaderTapDispatcher 独立点击与双击判定', () {
    test('翻页区零延迟触发，中间区单击延迟切 chrome、双击取消定时器并触发缩放', () async {
      final turns = <int>[];
      var chromeToggles = 0;
      final doubleTaps = <Offset>[];
      var idle = true;

      final dispatcher = ReaderTapDispatcher(
        isIdle: () => idle,
        onTurn: turns.add,
        onToggleChrome: () => chromeToggles++,
        onDoubleTapZoom: doubleTaps.add,
      );
      addTearDown(dispatcher.dispose);

      const viewport = SizeD(300, 600);

      // RTL 左侧为下一页，零延迟即时触发
      dispatcher.dispatchTap(
        const Offset(20, 300),
        viewport: viewport,
        tapZone: TapZonePreset.automatic,
        rightToLeft: true,
        doubleTapZoom: true,
      );
      expect(turns, <int>[1]);

      // 非 idle 状态忽略点击
      idle = false;
      dispatcher.dispatchTap(
        const Offset(20, 300),
        viewport: viewport,
        tapZone: TapZonePreset.automatic,
        rightToLeft: true,
        doubleTapZoom: true,
      );
      expect(turns, <int>[1]);
      idle = true;

      // 中间区连续点两下 → 触发双击缩放而不切 chrome
      dispatcher.dispatchTap(
        const Offset(150, 300),
        viewport: viewport,
        tapZone: TapZonePreset.automatic,
        rightToLeft: true,
        doubleTapZoom: true,
      );
      dispatcher.dispatchTap(
        const Offset(150, 300),
        viewport: viewport,
        tapZone: TapZonePreset.automatic,
        rightToLeft: true,
        doubleTapZoom: true,
      );
      expect(doubleTaps, <Offset>[const Offset(150, 300)]);
      expect(chromeToggles, 0);

      // 中间区关闭双击缩放时立即切 chrome
      dispatcher.dispatchTap(
        const Offset(150, 300),
        viewport: viewport,
        tapZone: TapZonePreset.automatic,
        rightToLeft: true,
        doubleTapZoom: false,
      );
      expect(chromeToggles, 1);

      // 开启双击缩放时，单击等待 kDoubleTapTimeout 后切 chrome
      dispatcher.dispatchTap(
        const Offset(150, 300),
        viewport: viewport,
        tapZone: TapZonePreset.automatic,
        rightToLeft: true,
        doubleTapZoom: true,
      );
      expect(chromeToggles, 1);
      await Future<void>.delayed(
        kDoubleTapTimeout + const Duration(milliseconds: 30),
      );
      expect(chromeToggles, 2);
    });
  });
}
