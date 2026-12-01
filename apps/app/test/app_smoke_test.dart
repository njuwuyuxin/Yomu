import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart' show MethodCall, SystemChannels;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:komga_api/komga_api.dart';
import 'package:yomu_domain/yomu_domain.dart';
import 'package:yomu/src/app.dart';
import 'package:yomu/src/providers/progress_providers.dart';
import 'package:yomu/src/data/progress/progress_store.dart';
import 'package:yomu/src/screens/library_screen.dart';
import 'package:yomu/src/screens/reading_now_screen.dart';
import 'package:yomu/src/screens/search_screen.dart';
import 'package:yomu/src/screens/settings_screen.dart';
import 'package:yomu/src/session/connection_service.dart';
import 'package:yomu/src/session/server_store.dart';
import 'package:yomu/src/session/session_controller.dart';
import 'package:yomu/src/widgets/floating_nav_bar.dart';

import 'golden/golden_harness.dart';
import 'support/fake_library.dart';
import 'support/fake_reader.dart';
import 'support/fakes.dart';
import 'support/test_source_overrides.dart';

/// 端到端冒烟：真实路由 + 真实会话守卫 + 假网络/假钥匙串。
void main() {
  setUpAll(loadAppFonts);

  Future<void> pumpApp(
    WidgetTester tester, {
    required ServerStore store,
    ConnectionService? service,
  }) async {
    tester.view.physicalSize = const Size(390 * 3, 844 * 3);
    tester.view.devicePixelRatio = 3;
    addTearDown(tester.view.reset);

    await tester.pumpWidget(
      ProviderScope(
        overrides: <Override>[
          serverStoreProvider.overrideWithValue(store),
          connectionServiceProvider.overrideWithValue(
            service ?? FakeConnectionService(),
          ),
          // 进度同步走内存库：冒烟测试不该打开 sqlite，也不该碰 path_provider 通道。
          progressStoreProvider.overrideWithValue(InMemoryProgressStore()),
          // 书架与阅读器都走假仓库：冒烟测试不该联网，也不能依赖真实服务器。
          ...testSourceOverrides(
            library: FakeLibraryRepository(series: demoShelf()),
            reader: FakeReaderRepository(pageCount: 19),
          ),
        ],
        child: const KomgaApp(),
      ),
    );
    await tester.pumpAndSettle();
  }

  Future<void> openConnectScreen(WidgetTester tester) async {
    final element = tester.element(find.byType(ReadingNowScreen));
    GoRouter.of(element).go('/connect');
    await tester.pumpAndSettle();
  }

  testWidgets('未登录 → 免登录直达首页，底部悬浮导航与全套标签可直接访问', (WidgetTester tester) async {
    await pumpApp(tester, store: InMemoryServerStore());
    expect(find.byType(ReadingNowScreen), findsOneWidget);
    expect(find.byType(FloatingNavBar), findsOneWidget);
    expect(find.text('Connect to your Komga server'), findsNothing);
  });

  testWidgets('已登录 → 冷启动直接进入首页，底部导航可见', (WidgetTester tester) async {
    await pumpApp(tester, store: InMemoryServerStore(storedServer()));
    expect(find.text('Library'), findsWidgets);
    expect(find.text('Frieren'), findsOneWidget);
    // 手机形态是自定义的悬浮玻璃导航（不再是 Material 的 NavigationBar）。
    expect(find.byType(FloatingNavBar), findsOneWidget);
    expect(find.byType(NavigationBar), findsNothing);
  });

  testWidgets('切 dock tab：主页面水平滑动，旧页离场', (WidgetTester tester) async {
    await pumpApp(tester, store: InMemoryServerStore(storedServer()));
    expect(find.byType(ReadingNowScreen), findsOneWidget);
    expect(find.byType(LibraryScreen), findsNothing);

    await tester.tap(find.byKey(const Key('nav-tab-1')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 80));

    expect(
      find.byType(ReadingNowScreen),
      findsOneWidget,
      reason: '滑动过程中旧页应仍可见',
    );
    expect(find.byType(LibraryScreen), findsOneWidget, reason: '滑动过程中新页应已进入');

    await tester.pumpAndSettle();
    expect(find.byType(ReadingNowScreen), findsNothing);
    expect(find.byType(LibraryScreen), findsOneWidget);
  });

  testWidgets('填写账号密码并连接 → 自动跳转回首页', (WidgetTester tester) async {
    final store = InMemoryServerStore();
    final service = FakeConnectionService();
    await pumpApp(tester, store: store, service: service);
    await openConnectScreen(tester);

    await tester.enterText(find.byType(TextField).at(0), 'komga.example.com');
    await tester.enterText(find.byType(TextField).at(1), 'me@example.com');
    await tester.enterText(find.byType(TextField).at(2), 'secret');
    await tester.tap(find.text('Connect'));
    await tester.pumpAndSettle();

    expect(find.text('Frieren'), findsOneWidget);
    expect(service.passwordCalls, 1);
    expect((await store.load())!.accountEmail, 'me@example.com');
  });

  testWidgets('连接失败 → 停留在连接页并显示错误', (WidgetTester tester) async {
    await pumpApp(
      tester,
      store: InMemoryServerStore(),
      service: FakeConnectionService(
        onConnect: (ServerAddress address, _) async => throw authError(),
      ),
    );
    await openConnectScreen(tester);

    await tester.enterText(
      find.byType(TextField).at(0),
      'https://k.example.com',
    );
    await tester.enterText(find.byType(TextField).at(1), 'me@example.com');
    await tester.enterText(find.byType(TextField).at(2), 'bad');
    await tester.tap(find.text('Connect'));
    await tester.pumpAndSettle();

    expect(find.text('Connect to your Komga server'), findsOneWidget);
    expect(
      find.textContaining('Incorrect email, password, or API key'),
      findsOneWidget,
    );
    expect(find.text('Library'), findsNothing);
  });

  testWidgets('切到 API Key 模式只需一个输入框', (WidgetTester tester) async {
    await pumpApp(tester, store: InMemoryServerStore());
    await openConnectScreen(tester);
    await tester.tap(find.text('API key'));
    await tester.pumpAndSettle();

    expect(find.text('Server address'), findsOneWidget);
    expect(find.text('API key'), findsWidgets);
    expect(find.text('Email'), findsNothing);
    expect(find.text('Password'), findsNothing);
  });

  testWidgets('从书架点进系列详情，再点进阅读器', (WidgetTester tester) async {
    await pumpApp(tester, store: InMemoryServerStore(storedServer()));

    await tester.tap(find.text('Frieren'));
    await tester.pumpAndSettle();
    expect(find.text('5 of 12 read'), findsOneWidget);
    expect(find.textContaining('Vol. 1'), findsOneWidget);

    await tester.tap(find.textContaining('Vol. 1'));
    await tester.pumpAndSettle();
    // 这本书服务端进度在第 5 页，阅读器应从上次位置继续，而不是从头开始。
    expect(find.text('5 / 19'), findsOneWidget);
  });

  /// 复现真实 NAS 的两种失败：地址写成 http（反代 400）+ 证书过期。
  testWidgets('http 端口 → 自动换 https，证书过期则先问用户', (WidgetTester tester) async {
    final store = InMemoryServerStore();
    final service = FakeConnectionService(
      onConnect: (ServerAddress address, TlsTrust trust) async {
        // 明文打到 HTTPS 端口：反代直接 400（实测 openresty 行为）。
        if (!address.isHttps) throw httpsRequiredError();
        // 证书过期：系统不认，必须用户确认后才放行（只放行这一张）。
        if (trust.isStrict) throw tlsError();
        return connectedOutcome(address);
      },
    );
    await pumpApp(tester, store: store, service: service);
    await openConnectScreen(tester);

    await tester.enterText(
      find.byType(TextField).at(0),
      'http://manga.example.com:4433',
    );
    await tester.enterText(find.byType(TextField).at(1), 'me@example.com');
    await tester.enterText(find.byType(TextField).at(2), 'secret');
    await tester.tap(find.text('Connect'));
    await tester.pumpAndSettle();

    // 停在连接页，把证书细节摊开，而不是丢一个 "400" 或"网络错误"。
    expect(find.byKey(const Key('certificate-panel')), findsOneWidget);
    expect(find.textContaining('*.yasai.site'), findsOneWidget);
    expect(find.textContaining('74:F8:1F:E1:67:D9:9B:4C'), findsOneWidget);
    expect(find.textContaining('expired on 2026-07-19'), findsOneWidget);
    expect(await store.load(), isNull, reason: '确认之前不落盘');

    await tester.tap(find.text('Connect anyway'));
    await tester.pumpAndSettle();

    // 确认后进书架，并只固定这一张证书。
    expect(find.text('Frieren'), findsWidgets);
    final saved = (await store.load())!;
    expect(saved.address.isHttps, isTrue, reason: '自动升级后的 https 地址才是能用的');
    expect(saved.certificateFingerprint, expiredCertificate().derSha256);
  });

  testWidgets('证书面板点 Cancel → 留在连接页，不保存', (WidgetTester tester) async {
    final store = InMemoryServerStore();
    await pumpApp(
      tester,
      store: store,
      service: FakeConnectionService(
        onConnect: (ServerAddress address, _) async => throw tlsError(),
      ),
    );
    await openConnectScreen(tester);

    await tester.tap(find.text('API key'));
    await tester.pumpAndSettle();
    await tester.enterText(
      find.byType(TextField).at(0),
      'https://manga.example.com',
    );
    await tester.enterText(find.byType(TextField).at(1), 'KEY');
    await tester.tap(find.text('Connect'));
    await tester.pumpAndSettle();

    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();

    expect(find.byKey(const Key('certificate-panel')), findsNothing);
    expect(find.text('Connect to your Komga server'), findsOneWidget);
    expect(await store.load(), isNull);
  });

  testWidgets('全局关闭过度滚动拉伸/辉光指示器，避免下拉时液态玻璃控件发黑或边缘色散', (
    WidgetTester tester,
  ) async {
    await pumpApp(tester, store: InMemoryServerStore(storedServer()));
    expect(find.byType(StretchingOverscrollIndicator), findsNothing);
    expect(find.byType(GlowingOverscrollIndicator), findsNothing);
  });

  testWidgets('从书架进入搜索页后，手势返回回到书架而不是退出应用', (WidgetTester tester) async {
    await pumpApp(tester, store: InMemoryServerStore(storedServer()));
    expect(find.byType(ReadingNowScreen), findsOneWidget);

    // 先切到书架页。
    await tester.tap(find.byKey(const Key('nav-tab-1')));
    await tester.pumpAndSettle();
    expect(find.byType(LibraryScreen), findsOneWidget);

    // 点右下角搜索圆球进入搜索页。
    await tester.tap(find.byKey(const Key('nav-tab-search')));
    await tester.pumpAndSettle();
    expect(find.byType(SearchScreen), findsOneWidget);
    expect(find.byType(LibraryScreen), findsNothing);

    // 模拟系统手势返回：应拦截 pop 并回到书架页。
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(find.byType(LibraryScreen), findsOneWidget);
    expect(find.byType(SearchScreen), findsNothing);
    expect(
      find.byKey(const Key('exit-confirm-snackbar')),
      findsNothing,
      reason: '搜索页返回是退 tab，不是退出 App，不该弹二次确认',
    );

    // 从正在读页进入搜索页，返回也应回到正在读页。
    await tester.tap(find.byKey(const Key('nav-tab-0')));
    await tester.pumpAndSettle();
    expect(find.byType(ReadingNowScreen), findsOneWidget);

    await tester.tap(find.byKey(const Key('nav-tab-search')));
    await tester.pumpAndSettle();
    expect(find.byType(SearchScreen), findsOneWidget);

    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(find.byType(ReadingNowScreen), findsOneWidget);
    expect(find.byType(SearchScreen), findsNothing);
    expect(find.byKey(const Key('exit-confirm-snackbar')), findsNothing);
  });

  testWidgets('根页面手势返回：首次只弹"再按一次退出程序"，窗口内第二次才结束 App', (
    WidgetTester tester,
  ) async {
    await pumpApp(tester, store: InMemoryServerStore(storedServer()));

    // 记录原生层收到的退出请求：第二次返回才应该出现。
    final popCalls = <String>[];
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      SystemChannels.platform,
      (MethodCall call) async {
        if (call.method == 'SystemNavigator.pop') popCalls.add(call.method);
        return null;
      },
    );
    addTearDown(
      () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        null,
      ),
    );

    // 不是只有首页才拦：先切到设置页再返回。
    await tester.tap(find.byKey(const Key('nav-tab-3')));
    await tester.pumpAndSettle();

    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();

    expect(find.byKey(const Key('exit-confirm-snackbar')), findsOneWidget);
    expect(find.text('Press back again to exit'), findsOneWidget);
    expect(popCalls, isEmpty, reason: '第一次返回只提示，不能直接退出');

    await tester.binding.handlePopRoute();
    await tester.pump();

    expect(popCalls, <String>[
      'SystemNavigator.pop',
    ], reason: '确认窗口内的第二次返回才结束 App');
  });

  testWidgets('push 的页面手势返回只退一页，不触发退出确认', (WidgetTester tester) async {
    await pumpApp(tester, store: InMemoryServerStore(storedServer()));

    await tester.tap(find.text('Frieren'));
    await tester.pumpAndSettle();
    expect(find.text('5 of 12 read'), findsOneWidget);

    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();

    expect(find.byType(ReadingNowScreen), findsOneWidget);
    expect(find.text('5 of 12 read'), findsNothing);
    expect(find.byKey(const Key('exit-confirm-snackbar')), findsNothing);
  });

  testWidgets('从设置页进入/退出搜索页的滑动方向与其他页面一致（右进右出）', (WidgetTester tester) async {
    await pumpApp(tester, store: InMemoryServerStore(storedServer()));

    // 切到设置页（分支 3）。
    await tester.tap(find.byKey(const Key('nav-tab-3')));
    await tester.pumpAndSettle();
    expect(find.byType(SettingsScreen), findsOneWidget);

    // 点右下角搜索圆球进入搜索页：设置页应向左滑出、搜索页从右侧滑入。
    await tester.tap(find.byKey(const Key('nav-tab-search')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 80));

    final settingsEntering = tester.getRect(find.byType(SettingsScreen));
    final searchEntering = tester.getRect(find.byType(SearchScreen));
    expect(settingsEntering.left, lessThan(0), reason: '设置页应向左滑出');
    expect(searchEntering.left, greaterThan(0), reason: '搜索页应从右侧滑入');

    await tester.pumpAndSettle();
    expect(find.byType(SearchScreen), findsOneWidget);
    expect(find.byType(SettingsScreen), findsNothing);

    // 手势返回设置页：搜索页应向右滑出、设置页从左侧滑回。
    await tester.binding.handlePopRoute();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 80));

    final searchExiting = tester.getRect(find.byType(SearchScreen));
    final settingsReturning = tester.getRect(find.byType(SettingsScreen));
    expect(searchExiting.left, greaterThan(0), reason: '搜索页退出时应向右滑出');
    expect(settingsReturning.left, lessThan(0), reason: '设置页返回时应从左侧滑入');

    await tester.pumpAndSettle();
    expect(find.byType(SettingsScreen), findsOneWidget);
    expect(find.byType(SearchScreen), findsNothing);
  });

  testWidgets('搜索页关闭键盘后离开，下次再次进入搜索页仍自动聚焦弹出键盘', (WidgetTester tester) async {
    await pumpApp(tester, store: InMemoryServerStore(storedServer()));

    // 首次进入搜索页：自动聚焦。
    await tester.tap(find.byKey(const Key('nav-tab-search')));
    await tester.pumpAndSettle();
    final editable = tester.widget<EditableText>(
      find.descendant(
        of: find.byKey(const Key('search-field')),
        matching: find.byType(EditableText),
      ),
    );
    expect(editable.focusNode.hasFocus, isTrue, reason: '首次进入搜索页应自动聚焦');

    // 点击空白处收起键盘。
    final screenSize = tester.getSize(find.byType(SearchScreen));
    await tester.tapAt(Offset(screenSize.width / 2, screenSize.height / 2));
    await tester.pumpAndSettle();
    expect(editable.focusNode.hasFocus, isFalse, reason: '点击空白处应失焦收起键盘');

    // 返回上一页后再次进入搜索页：应重新聚焦弹出键盘。
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(find.byType(ReadingNowScreen), findsOneWidget);

    await tester.tap(find.byKey(const Key('nav-tab-search')));
    await tester.pumpAndSettle();
    expect(find.byType(SearchScreen), findsOneWidget);
    expect(editable.focusNode.hasFocus, isTrue, reason: '再次进入搜索页应重新自动聚焦');
  });
}
