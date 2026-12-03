import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:yomu_design_system/yomu_design_system.dart';

/// Yomu 品牌标（App 图标里的纸面书页）。
///
/// 图片由 `tool/brand_assets.py` 从 `docs/assets/app_icon.png` 派生，启动页与连接页
/// 共用；原生启动屏用的是同一枚标的 112dp 缩放，冷启动切到 Flutter 时不会跳变。
///
/// 墨水屏转灰阶：主题规则是"不留品牌色"，而这张图里有一枚朱红 Y 章。
class BrandMark extends StatelessWidget {
  const BrandMark({required this.size, super.key});

  static const String _asset = 'assets/branding/brand_mark.png';

  final double size;

  /// 亮度加权灰阶（Rec. 709）。
  static const ColorFilter _einkGray = ColorFilter.matrix(<double>[
    0.2126, 0.7152, 0.0722, 0, 0, //
    0.2126, 0.7152, 0.0722, 0, 0, //
    0.2126, 0.7152, 0.0722, 0, 0, //
    0, 0, 0, 1, 0, //
  ]);

  /// `runApp` 之前预热解码。
  ///
  /// 原生启动屏消失时 Flutter 才画第一帧；不预热的话第一帧里图还没解出来，
  /// 标会先消失再闪回来。失败不阻塞启动（装饰性资源不打断主流程）。
  static Future<void> precache() async {
    final stream = const AssetImage(_asset).resolve(ImageConfiguration.empty);
    final completer = Completer<void>();
    late ImageStreamListener listener;

    void finish() {
      stream.removeListener(listener);
      if (!completer.isCompleted) completer.complete();
    }

    listener = ImageStreamListener(
      (ImageInfo info, bool synchronousCall) => finish(),
      onError: (Object error, StackTrace? stackTrace) => finish(),
    );
    stream.addListener(listener);
    await completer.future;
  }

  @override
  Widget build(BuildContext context) {
    final mark = Image.asset(
      _asset,
      width: size,
      height: size,
      filterQuality: FilterQuality.medium,
    );
    if (!AppTheme.isEink(Theme.of(context))) return mark;
    return ColorFiltered(colorFilter: _einkGray, child: mark);
  }
}
