import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:yomu/src/app.dart';
import 'package:yomu/src/data/logging/app_logger.dart';
import 'package:yomu/src/data/logging/rolling_file_log_sink.dart';
import 'package:yomu/src/widgets/brand_mark.dart';
import 'package:yomu_design_system/yomu_design_system.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  // 在业务与渲染启动之前尽早接管全局错误与 debugPrint 落盘。
  AppLogger.instance.installGlobalHooks(
    sink: RollingFileLogSink(directoryProvider: AppLogger.defaultLogDirectory),
  );
  // 液态玻璃着色器：只在 Impeller 上加载；失败自动用合成版玻璃。
  await LiquidGlassProgram.ensureLoaded(
    onError: (Object error) => AppLogger.instance.warning(
      'LiquidGlassProgram',
      'fallback to composited glass',
      error: error,
    ),
  );
  // 原生启动屏与 Flutter 启动页是同一枚标：先解码好，切过来不闪。
  await BrandMark.precache();
  runApp(const ProviderScope(child: KomgaApp()));
}
