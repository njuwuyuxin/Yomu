import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart' show SynchronousFuture;
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_test/flutter_test.dart';
import 'package:yomu/l10n/app_localizations.dart';
import 'package:yomu/l10n/l10n.dart';
import 'package:material_ui/material_ui.dart';

/// 黄金图工具。
///
/// 设计要点：
/// 1. **尺寸与 DPR 显式指定**，不依赖测试默认值（默认 800×600 会掩盖平板问题）；
/// 2. **加载真实字体**（Roboto + MaterialIcons），否则文字/图标全是方块，Agent 看不出问题；
/// 3. 基线平台固定为 Windows（与 CI 的 `windows-latest` 一致），见 docs/environment-setup.md。
const double kGoldenDevicePixelRatio = 3.0;

/// 常用画布尺寸。
abstract final class GoldenSizes {
  static const Size phone = Size(390, 844);
  static const Size phoneLandscape = Size(844, 390);
  static const Size tablet = Size(1024, 768);
  static const Size eink = Size(758, 1024);
}

/// 加载应用字体与 Material 图标字体。
///
/// `FLUTTER_ROOT` 由 `flutter test` 注入，因此在 CI 上也成立。
Future<void> loadAppFonts() async {
  Future<void> load(String family, List<String> paths) async {
    final loader = FontLoader(family);
    var loaded = false;
    for (final path in paths) {
      final file = File(path);
      if (!file.existsSync()) continue;
      final bytes = Uint8List.fromList(file.readAsBytesSync());
      loader.addFont(Future<ByteData>.value(ByteData.view(bytes.buffer)));
      loaded = true;
    }
    if (loaded) await loader.load();
  }

  await load('Roboto', <String>[
    'assets/fonts/Roboto-Regular.ttf',
    'assets/fonts/Roboto-Medium.ttf',
  ]);

  // 中文：Noto Sans SC 子集（只含 app_zh.arb 与测试里出现的字，OFL，见 ADR 0004）。
  // 仅测试使用，不打进 App——真机走系统中文字体。
  await load('NotoSansSC', <String>[
    'test/fonts/NotoSansSC-Regular-subset.ttf',
  ]);

  final flutterRoot = Platform.environment['FLUTTER_ROOT'];
  if (flutterRoot != null) {
    await load('MaterialIcons', <String>[
      '$flutterRoot/bin/cache/artifacts/material_fonts/materialicons-regular.otf',
    ]);
  }
}

/// 给主题套上测试字体（仅测试用，不污染设计系统）。
///
/// 中文字形回退到 NotoSansSC 子集：没有回退时汉字是占位方块。
ThemeData withTestFont(ThemeData base) => base.copyWith(
  textTheme: base.textTheme.apply(
    fontFamily: 'Roboto',
    fontFamilyFallback: _testFallback,
    bodyColor: base.textTheme.bodyMedium?.color,
  ),
  primaryTextTheme: base.primaryTextTheme.apply(
    fontFamily: 'Roboto',
    fontFamilyFallback: _testFallback,
  ),
);

const List<String> _testFallback = <String>['NotoSansSC'];

/// 以指定画布尺寸渲染一个页面。
///
/// [overrides] 用于把会话/网络等依赖替换成内存实现，避免黄金图被平台通道错误污染。
/// [settle] 设为 false 适用于含无限动画的页面（如带 spinner 的 splash）。
/// [precacheImages] 用于需要真实封面的页面：测试的假时钟不会推进图片解码，
/// 必须先在真实事件循环里把字节解成 `ui.Image` 塞进 ImageCache，
/// 否则截图里只有占位块（实测过，别指望 pumpAndSettle 能等出来）。
///
/// [act] 在首帧之后执行一次交互（例如切到双页模式），用来给"同一页面的不同状态"出基线。
Future<void> pumpGoldenScreen(
  WidgetTester tester, {
  required Widget screen,
  required Size size,
  required ThemeData theme,
  double textScale = 1.0,

  /// 界面语言；中文基线传 Locale('zh')。
  Locale locale = const Locale('en'),
  List<Override> overrides = const <Override>[],
  bool settle = true,
  List<Uint8List> precacheImages = const <Uint8List>[],

  /// 需要 `Image.asset` 的页面：测试的假时钟推不动资源加载，必须先在真实
  /// 事件循环里把资源流跑完（解码结果会落到 `ImageCache` 的正确 key 上）。
  /// 路径相对 `apps/app`（与 `flutter test` 的工作目录一致）。
  List<String> precacheAssets = const <String>[],

  /// act 结束后再放一小段**真实时间**给异步解码（`Image.memory(cacheWidth:)` 的
  /// ResizeImage 走真实解码，测试的假时钟推不动它，会截到黑块）。
  bool settleAfterActWithRealTime = false,

  /// 首帧之后就放一小段真实时间给异步解码（不依赖 [act]）。
  /// 阅读器的缩略图滑条一直挂在树上，需要它。
  bool realTimeSettle = false,
  Future<void> Function(WidgetTester tester)? act,
}) async {
  tester.view.physicalSize = Size(
    size.width * kGoldenDevicePixelRatio,
    size.height * kGoldenDevicePixelRatio,
  );
  tester.view.devicePixelRatio = kGoldenDevicePixelRatio;
  addTearDown(tester.view.reset);

  if (precacheImages.isNotEmpty) {
    await tester.runAsync(() async {
      for (final bytes in precacheImages) {
        final image = await decodeImageFromList(bytes);
        PaintingBinding.instance.imageCache.putIfAbsent(
          MemoryImage(bytes),
          () => OneFrameImageStreamCompleter(
            SynchronousFuture<ImageInfo>(ImageInfo(image: image)),
          ),
        );
      }
    });
  }

  if (precacheAssets.isNotEmpty) {
    await tester.runAsync(() async {
      // `ImageCache` 是按 `obtainKey` 解析后的 AssetBundleImageKey 存的，直接
      // putIfAbsent(AssetImage) 不会命中；必须真跑一遍资源流，让解码结果落到
      // 正确的 key 上。否则第一张 `Image.asset` 在测试里永远是空图。
      for (final asset in precacheAssets) {
        final stream = AssetImage(asset).resolve(ImageConfiguration.empty);
        final completer = Completer<void>();
        late ImageStreamListener listener;
        listener = ImageStreamListener(
          (ImageInfo info, bool synchronousCall) {
            stream.removeListener(listener);
            if (!completer.isCompleted) completer.complete();
          },
          onError: (Object error, StackTrace? stack) {
            stream.removeListener(listener);
            if (!completer.isCompleted) completer.completeError(error, stack);
          },
        );
        stream.addListener(listener);
        await completer.future;
      }
    });
  }

  await tester.pumpWidget(
    ProviderScope(
      overrides: overrides,
      child: MaterialApp(
        debugShowCheckedModeBanner: false,
        locale: locale,
        localizationsDelegates: appLocalizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        theme: withTestFont(theme),
        home: screen,
        builder: (BuildContext context, Widget? child) {
          final media = MediaQuery.of(context);
          return MediaQuery(
            data: media.copyWith(textScaler: TextScaler.linear(textScale)),
            child: child ?? const SizedBox.shrink(),
          );
        },
      ),
    ),
  );
  if (settle) {
    await tester.pumpAndSettle();
  } else {
    await tester.pump(const Duration(milliseconds: 50));
  }

  if (realTimeSettle) {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 300)),
    );
    if (settle) await tester.pumpAndSettle();
  }

  if (act != null) {
    await act(tester);
    await tester.pumpAndSettle();
    if (settleAfterActWithRealTime) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 300)),
      );
      await tester.pumpAndSettle();
    }
  }

  // `Image.asset` 的 ImageInfo 可能在 pumpAndSettle 结束后才交给 RawImage；
  // 不补这一帧，基线里品牌标会是空的（pump 只画一帧、不推进时间，动画不受影响）。
  await tester.pump();
}

/// 与基线比对。基线在 `test/golden/goldens/` 下，命名约定：
/// `<页面>@<形态>_<主题>[_<文本缩放>].png`。
Future<void> expectGolden(WidgetTester tester, String name) {
  return expectLater(
    find.byType(MaterialApp),
    matchesGoldenFile('goldens/$name.png'),
  );
}
