import 'dart:ui' show Tristate;

import 'package:flutter_test/flutter_test.dart';
import 'package:yomu_design_system/yomu_design_system.dart';
import 'package:material_ui/material_ui.dart';

/// 玻璃控件（标题栏 / 圆球 / 胶囊按钮 / 分段 / 搜索框 / 分组卡）的行为测试。
///
/// 这里钉的是"页面改版后仍必须成立"的契约：点击派发、读屏标签、墨水屏退化、
/// 标题栏滚动后仍钉在顶部、搜索框清除键。视觉由黄金图负责。
void main() {
  Widget host(Widget child, {ThemeData? theme}) => MaterialApp(
    theme: theme ?? AppTheme.light(),
    home: Scaffold(body: Center(child: child)),
  );

  group('GlassIconButton', () {
    testWidgets('点按派发、读屏标签就是 tooltip 文案、点击区不小于 48', (
      WidgetTester tester,
    ) async {
      final handle = tester.ensureSemantics();
      var taps = 0;
      await tester.pumpWidget(
        host(
          GlassIconButton(
            icon: Icons.search,
            label: 'Search',
            onPressed: () => taps++,
          ),
        ),
      );

      expect(find.bySemanticsLabel('Search'), findsOneWidget);
      expect(find.byTooltip('Search'), findsOneWidget);
      final size = tester.getSize(find.byType(GlassIconButton));
      expect(size.width, greaterThanOrEqualTo(48));
      expect(size.height, greaterThanOrEqualTo(48));

      await tester.tap(find.byType(GlassIconButton));
      await tester.pumpAndSettle();
      expect(taps, 1);
      handle.dispose();
    });

    testWidgets('墨水屏：不建 BackdropFilter（纸底墨边由材质退化）', (
      WidgetTester tester,
    ) async {
      await tester.pumpWidget(
        host(
          GlassIconButton(icon: Icons.close, label: 'Close', onPressed: () {}),
          theme: AppTheme.eink(),
        ),
      );
      expect(find.byType(BackdropFilter), findsNothing);
    });
  });

  group('GlassBarAction', () {
    testWidgets('支持禁用态：不触发回调且语义标记为 disabled', (WidgetTester tester) async {
      final handle = tester.ensureSemantics();
      var taps = 0;
      await tester.pumpWidget(
        host(
          const GlassBarAction(
            icon: Icons.done_all,
            label: 'Mark all read',
            onPressed: null,
          ),
        ),
      );
      await tester.pumpAndSettle();

      final node = tester.getSemantics(find.bySemanticsLabel('Mark all read'));
      expect(node.flagsCollection.isEnabled, Tristate.isFalse);
      await tester.tap(find.byType(GlassBarAction), warnIfMissed: false);
      await tester.pumpAndSettle();
      expect(taps, 0);

      await tester.pumpWidget(
        host(
          GlassBarAction(
            icon: Icons.done_all,
            label: 'Mark all read',
            onPressed: () => taps++,
          ),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byType(GlassBarAction));
      await tester.pumpAndSettle();
      expect(taps, 1);
      handle.dispose();
    });
  });

  group('GlassPillButton', () {
    testWidgets('点按派发；busy 时不派发也不可点', (WidgetTester tester) async {
      var taps = 0;
      await tester.pumpWidget(
        host(GlassPillButton(label: 'Continue', onPressed: () => taps++)),
      );
      await tester.tap(find.byType(GlassPillButton));
      await tester.pumpAndSettle();
      expect(taps, 1);

      await tester.pumpWidget(
        host(
          GlassPillButton(
            label: 'Continue',
            busy: true,
            onPressed: () => taps++,
          ),
        ),
      );
      // 转圈是无限动画：这里不能 pumpAndSettle。
      await tester.pump();
      await tester.tap(find.byType(GlassPillButton));
      await tester.pump();
      expect(taps, 1, reason: '提交中再点不应重复提交');
      expect(find.byType(CircularProgressIndicator), findsOneWidget);
      // 让转圈的 ticker 在测试结束前停掉。
      await tester.pumpWidget(const SizedBox.shrink());
    });

    testWidgets('compact 与 chrome 材质：高度缩小且不走液态玻璃色散档', (
      WidgetTester tester,
    ) async {
      await tester.pumpWidget(
        host(
          GlassPillButton(
            label: 'Merge',
            icon: Icons.auto_stories_outlined,
            compact: true,
            materialKind: AppMaterialKind.chrome,
            foregroundColor: Colors.white,
            onPressed: () {},
          ),
        ),
      );

      final size = tester.getSize(find.byType(GlassPillButton));
      expect(size.height, AppSizes.compactPillHeight);
      expect(size.height, lessThan(AppSizes.minTouch));
      final surface = tester.widget<GlassSurface>(find.byType(GlassSurface));
      expect(surface.kind, AppMaterialKind.chrome);
    });
  });

  group('GlassSegmentedControl', () {
    testWidgets('点未选中的段才派发；选中段有 selected 语义', (WidgetTester tester) async {
      final calls = <String>[];
      await tester.pumpWidget(
        host(
          GlassSegmentedControl<String>(
            segments: const <GlassSegment<String>>[
              GlassSegment<String>(
                value: 'a',
                label: 'Alpha',
                key: Key('seg-a'),
              ),
              GlassSegment<String>(
                value: 'b',
                label: 'Beta',
                key: Key('seg-b'),
              ),
            ],
            selected: 'a',
            onSelected: calls.add,
          ),
        ),
      );

      await tester.tap(find.text('Alpha'));
      await tester.pumpAndSettle();
      expect(calls, isEmpty, reason: '重复点当前段不该回调');

      await tester.tap(find.text('Beta'));
      await tester.pumpAndSettle();
      expect(calls, <String>['b']);

      final handle = tester.ensureSemantics();
      final semantics = tester.getSemantics(find.byKey(const Key('seg-a')));
      expect(semantics.flagsCollection.isSelected, Tristate.isTrue);
      handle.dispose();
    });

    testWidgets('横向滚动模式：选项多也不溢出', (WidgetTester tester) async {
      await tester.pumpWidget(
        host(
          SizedBox(
            width: 240,
            child: GlassSegmentedControl<int>(
              scrollable: true,
              segments: <GlassSegment<int>>[
                for (var i = 0; i < 8; i++)
                  GlassSegment<int>(
                    value: i,
                    label: 'Library $i',
                    key: Key('seg-$i'),
                  ),
              ],
              selected: 0,
              onSelected: (_) {},
            ),
          ),
        ),
      );
      expect(tester.takeException(), isNull);
      expect(find.text('Library 7'), findsOneWidget);
      await tester.pumpAndSettle();
      final pill = tester.getRect(
        find.byKey(const Key('sliding-selection-pill')),
      );
      final slot = tester.getRect(find.byKey(const Key('seg-0')));
      expect(pill.left, moreOrLessEquals(slot.left, epsilon: 0.01));
      expect(pill.width, moreOrLessEquals(slot.width, epsilon: 0.01));
    });

    testWidgets('切换段时选中胶囊从旧段弹簧滑到新段', (WidgetTester tester) async {
      var selected = 0;
      await tester.pumpWidget(
        host(
          StatefulBuilder(
            builder: (BuildContext context, StateSetter setState) {
              return SizedBox(
                width: 320,
                child: GlassSegmentedControl<int>(
                  segments: const <GlassSegment<int>>[
                    GlassSegment<int>(
                      value: 0,
                      label: 'Collections',
                      key: Key('seg-collections'),
                    ),
                    GlassSegment<int>(
                      value: 1,
                      label: 'Read lists',
                      key: Key('seg-read-lists'),
                    ),
                  ],
                  selected: selected,
                  onSelected: (int value) => setState(() => selected = value),
                ),
              );
            },
          ),
        ),
      );
      await tester.pumpAndSettle();

      final from = tester.getRect(
        find.byKey(const Key('sliding-selection-pill')),
      );
      final targetSlot = tester.getRect(
        find.byKey(const Key('seg-read-lists')),
      );

      await tester.tap(find.text('Read lists'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 60));

      final midway = tester.getRect(
        find.byKey(const Key('sliding-selection-pill')),
      );
      expect(midway.left, greaterThan(from.left + 1));
      expect(
        midway.left,
        lessThan(targetSlot.left - 1),
        reason: '60ms 时应还在半路，而不是瞬间到位',
      );

      await tester.pumpAndSettle();
      final settled = tester.getRect(
        find.byKey(const Key('sliding-selection-pill')),
      );
      expect(settled.left, moreOrLessEquals(targetSlot.left, epsilon: 0.01));
      expect(settled.width, moreOrLessEquals(targetSlot.width, epsilon: 0.01));
    });

    testWidgets('墨水屏：切换段不跑弹簧，选中反白直接到新段', (WidgetTester tester) async {
      var selected = 0;
      await tester.pumpWidget(
        host(
          StatefulBuilder(
            builder: (BuildContext context, StateSetter setState) {
              return SizedBox(
                width: 320,
                child: GlassSegmentedControl<int>(
                  segments: const <GlassSegment<int>>[
                    GlassSegment<int>(
                      value: 0,
                      label: 'Collections',
                      key: Key('seg-collections'),
                    ),
                    GlassSegment<int>(
                      value: 1,
                      label: 'Read lists',
                      key: Key('seg-read-lists'),
                    ),
                  ],
                  selected: selected,
                  onSelected: (int value) => setState(() => selected = value),
                ),
              );
            },
          ),
          theme: AppTheme.eink(),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.text('Read lists'));
      await tester.pump();

      final slot = tester.getRect(find.byKey(const Key('seg-read-lists')));
      final pill = tester.getRect(
        find.byKey(const Key('sliding-selection-pill')),
      );
      expect(pill.left, moreOrLessEquals(slot.left, epsilon: 0.01));
      final selectedLabel = tester.widget<Text>(find.text('Read lists'));
      expect(selectedLabel.style?.color, AppTheme.einkPaper);
    });

    testWidgets('传入连续 position 时，胶囊与文字颜色实时同步且钳位边界', (
      WidgetTester tester,
    ) async {
      final position = ValueNotifier<double>(0);
      addTearDown(position.dispose);

      await tester.pumpWidget(
        host(
          SizedBox(
            width: 320,
            child: GlassSegmentedControl<int>(
              segments: const <GlassSegment<int>>[
                GlassSegment<int>(
                  value: 0,
                  label: 'Collections',
                  key: Key('seg-collections'),
                ),
                GlassSegment<int>(
                  value: 1,
                  label: 'Read lists',
                  key: Key('seg-read-lists'),
                ),
              ],
              selected: 0,
              position: position,
              onSelected: (_) {},
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      final slot0 = tester.getRect(find.byKey(const Key('seg-collections')));
      final slot1 = tester.getRect(find.byKey(const Key('seg-read-lists')));
      final pillFinder = find.byKey(const Key('sliding-selection-pill'));

      expect(
        tester.getRect(pillFinder).left,
        moreOrLessEquals(slot0.left, epsilon: 0.01),
      );

      // 滑动到 40%：无需等待 settled，单帧即同步到 40% 位置。
      position.value = 0.4;
      await tester.pump();
      final at40 = tester.getRect(pillFinder);
      expect(
        at40.left,
        moreOrLessEquals(
          slot0.left + (slot1.left - slot0.left) * 0.4,
          epsilon: 0.01,
        ),
      );
      expect(
        tester.widget<Text>(find.text('Collections')).style?.fontWeight,
        FontWeight.w600,
      );

      // 过半（60%）：胶囊与字重同步切换。
      position.value = 0.6;
      await tester.pump();
      final at60 = tester.getRect(pillFinder);
      expect(
        at60.left,
        moreOrLessEquals(
          slot0.left + (slot1.left - slot0.left) * 0.6,
          epsilon: 0.01,
        ),
      );
      expect(
        tester.widget<Text>(find.text('Read lists')).style?.fontWeight,
        FontWeight.w600,
      );

      // 越界值被钳位到两端槽位。
      position.value = -0.3;
      await tester.pump();
      expect(
        tester.getRect(pillFinder).left,
        moreOrLessEquals(slot0.left, epsilon: 0.01),
      );
      position.value = 1.4;
      await tester.pump();
      expect(
        tester.getRect(pillFinder).left,
        moreOrLessEquals(slot1.left, epsilon: 0.01),
      );
    });

    testWidgets('连续 position 在 RTL 下从右向左插值，在墨水屏下过半瞬切', (
      WidgetTester tester,
    ) async {
      final position = ValueNotifier<double>(0.25);
      addTearDown(position.dispose);

      // RTL：槽位 0 在右、槽位 1 在左。
      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.light(),
          home: Directionality(
            textDirection: TextDirection.rtl,
            child: Scaffold(
              body: Center(
                child: SizedBox(
                  width: 320,
                  child: GlassSegmentedControl<int>(
                    segments: const <GlassSegment<int>>[
                      GlassSegment<int>(
                        value: 0,
                        label: 'A',
                        key: Key('seg-a'),
                      ),
                      GlassSegment<int>(
                        value: 1,
                        label: 'B',
                        key: Key('seg-b'),
                      ),
                    ],
                    selected: 0,
                    position: position,
                    onSelected: (_) {},
                  ),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      final slot0 = tester.getRect(find.byKey(const Key('seg-a')));
      final slot1 = tester.getRect(find.byKey(const Key('seg-b')));
      expect(slot0.left, greaterThan(slot1.left));
      final pillRtl = tester.getRect(
        find.byKey(const Key('sliding-selection-pill')),
      );
      expect(
        pillRtl.left,
        moreOrLessEquals(
          slot0.left + (slot1.left - slot0.left) * 0.25,
          epsilon: 0.01,
        ),
      );

      // 墨水屏：0.4 钉在槽位 0，0.6 瞬切到槽位 1，不画灰阶过渡。
      position.value = 0.4;
      await tester.pumpWidget(
        host(
          SizedBox(
            width: 320,
            child: GlassSegmentedControl<int>(
              segments: const <GlassSegment<int>>[
                GlassSegment<int>(value: 0, label: 'A', key: Key('seg-a')),
                GlassSegment<int>(value: 1, label: 'B', key: Key('seg-b')),
              ],
              selected: 0,
              position: position,
              onSelected: (_) {},
            ),
          ),
          theme: AppTheme.eink(),
        ),
      );
      await tester.pumpAndSettle();

      final einkSlot0 = tester.getRect(find.byKey(const Key('seg-a')));
      final einkSlot1 = tester.getRect(find.byKey(const Key('seg-b')));
      final pillFinder = find.byKey(const Key('sliding-selection-pill'));
      expect(
        tester.getRect(pillFinder).left,
        moreOrLessEquals(einkSlot0.left, epsilon: 0.01),
      );
      expect(
        tester.widget<Text>(find.text('A')).style?.color,
        AppTheme.einkPaper,
      );

      position.value = 0.6;
      await tester.pump();
      expect(
        tester.getRect(pillFinder).left,
        moreOrLessEquals(einkSlot1.left, epsilon: 0.01),
      );
      expect(
        tester.widget<Text>(find.text('B')).style?.color,
        AppTheme.einkPaper,
      );
    });
  });

  group('GlassSearchField', () {
    testWidgets('输入触发 onChanged；有内容才出现清除键，点它清空', (WidgetTester tester) async {
      final controller = TextEditingController();
      addTearDown(controller.dispose);
      final changes = <String>[];
      await tester.pumpWidget(
        host(
          GlassSearchField(
            controller: controller,
            hintText: 'Search series',
            clearLabel: 'Clear',
            onChanged: changes.add,
          ),
        ),
      );

      expect(find.byIcon(Icons.cancel), findsNothing);
      await tester.enterText(find.byType(TextField), 'vaga');
      await tester.pump();
      expect(controller.text, 'vaga');
      expect(changes.last, 'vaga');
      expect(find.byIcon(Icons.cancel), findsOneWidget);
      expect(find.byTooltip('Clear'), findsOneWidget);

      await tester.tap(find.byIcon(Icons.cancel));
      await tester.pump();
      expect(controller.text, isEmpty);
      expect(changes.last, isEmpty);
      expect(find.byIcon(Icons.cancel), findsNothing);
    });

    testWidgets('放入 GlassHeader（高度 56）时图标、提示词与清除键均垂直居中', (
      WidgetTester tester,
    ) async {
      final controller = TextEditingController();
      addTearDown(controller.dispose);
      await tester.pumpWidget(
        host(
          GlassHeader(
            bar: GlassSearchField(
              controller: controller,
              hintText: 'Search series, books, authors...',
              clearLabel: 'Clear',
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      final surfaceRect = tester.getRect(find.byType(GlassSurface));
      expect(surfaceRect.height, AppSizes.glassHeaderHeight);

      final iconRect = tester.getRect(find.byIcon(Icons.search));
      expect(
        iconRect.center.dy,
        moreOrLessEquals(surfaceRect.center.dy, epsilon: 0.5),
      );

      final editableRect = tester.getRect(find.byType(EditableText));
      expect(
        editableRect.center.dy,
        moreOrLessEquals(surfaceRect.center.dy, epsilon: 1.0),
      );

      await tester.enterText(find.byType(TextField), 'frieren');
      await tester.pump();
      final clearRect = tester.getRect(find.byIcon(Icons.cancel));
      expect(
        clearRect.center.dy,
        moreOrLessEquals(surfaceRect.center.dy, epsilon: 0.5),
      );
    });
  });

  group('GlassHeader', () {
    testWidgets('默认条里有标题与动作；高度等于标题栏 token', (WidgetTester tester) async {
      var taps = 0;
      await tester.pumpWidget(
        host(
          GlassHeader(
            title: const Text('Library'),
            actions: <Widget>[
              GlassBarAction(
                icon: Icons.sort,
                label: 'Sort',
                onPressed: () => taps++,
              ),
            ],
            trailing: GlassIconButton(
              icon: Icons.collections_bookmark_outlined,
              label: 'Collections',
              onPressed: () {},
            ),
          ),
        ),
      );

      expect(find.text('Library'), findsOneWidget);
      expect(tester.getSize(find.text('Library')).height, greaterThan(0));
      expect(
        tester.getSize(find.byType(GlassSurface).first).height,
        AppSizes.glassHeaderHeight,
      );
      await tester.tap(find.byTooltip('Sort'));
      await tester.pumpAndSettle();
      expect(taps, 1);
    });

    testWidgets('不给 title / bar 时中间不画胶囊，只留两端圆球', (WidgetTester tester) async {
      await tester.pumpWidget(
        host(
          GlassHeader(
            leading: GlassIconButton(
              icon: Icons.chevron_left,
              label: 'Back',
              onPressed: () {},
            ),
            trailing: GlassIconButton(
              icon: Icons.done_all,
              label: 'More',
              onPressed: () {},
            ),
          ),
        ),
      );

      // 只剩两端圆球的玻璃底；中间标题胶囊不存在（系列详情标题已在头部）。
      expect(find.byType(GlassSurface), findsNWidgets(2));
      expect(find.byType(GlassIconButton), findsNWidgets(2));
      expect(find.text('Series'), findsNothing);
    });

    testWidgets('自定义 bar 整条替换（搜索页 / 收藏集分段）', (WidgetTester tester) async {
      await tester.pumpWidget(
        host(
          GlassHeader(
            bar: GlassSegmentedControl<int>(
              segments: const <GlassSegment<int>>[
                GlassSegment<int>(value: 0, label: 'Collections'),
                GlassSegment<int>(value: 1, label: 'Read lists'),
              ],
              selected: 0,
              onSelected: (_) {},
            ),
          ),
        ),
      );
      expect(find.text('Collections'), findsOneWidget);
      expect(find.text('Read lists'), findsOneWidget);
    });

    testWidgets('sliver 版钉在顶上：滚动后标题仍在可点区域', (WidgetTester tester) async {
      tester.view.physicalSize = const Size(390 * 3, 844 * 3);
      tester.view.devicePixelRatio = 3;
      addTearDown(tester.view.reset);

      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.light(),
          home: Scaffold(
            body: CustomScrollView(
              slivers: <Widget>[
                const GlassHeaderSliver(
                  header: GlassHeader(title: Text('Library')),
                ),
                SliverList.builder(
                  itemCount: 30,
                  itemBuilder: (BuildContext context, int index) =>
                      SizedBox(height: 80, child: Text('row $index')),
                ),
              ],
            ),
          ),
        ),
      );

      final before = tester.getTopLeft(find.text('Library'));
      await tester.drag(find.byType(CustomScrollView), const Offset(0, -600));
      await tester.pumpAndSettle();
      expect(find.text('Library'), findsOneWidget);
      expect(tester.getTopLeft(find.text('Library')).dy, before.dy);
      expect(find.text('row 0'), findsNothing);
    });

    testWidgets('appBar 版：preferredSize 不含状态栏，由 SafeArea 补', (
      WidgetTester tester,
    ) async {
      expect(
        const GlassTopBar(header: GlassHeader(title: Text('Detail')))
            .preferredSize
            .height,
        AppSizes.glassHeaderClearance,
      );
    });
  });

  group('GlassMenuButton', () {
    testWidgets('菜单面是玻璃；菜单项文本按菜单中线居中，对勾在左侧不挤文本', (WidgetTester tester) async {
      await tester.pumpWidget(
        host(
          GlassMenuButton(
            icon: Icons.filter_list,
            label: 'Filter',
            menuChildren: <Widget>[
              GlassMenuItemButton(
                label: 'Short',
                checked: true,
                onPressed: () {},
              ),
              GlassMenuItemButton(
                label: 'A much longer label',
                onPressed: () {},
              ),
            ],
          ),
        ),
      );

      await tester.tap(find.byType(GlassMenuButton));
      await tester.pumpAndSettle();

      expect(find.byType(BackdropFilter), findsWidgets, reason: '二级菜单也是玻璃');

      final card = find
          .ancestor(of: find.text('Short'), matching: find.byType(GlassSurface))
          .first;
      final cardRect = tester.getRect(card);
      final shortRect = tester.getRect(find.text('Short'));
      final longRect = tester.getRect(find.text('A much longer label'));
      expect(
        shortRect.center.dx,
        moreOrLessEquals(cardRect.center.dx, epsilon: 1),
      );
      expect(
        longRect.center.dx,
        moreOrLessEquals(cardRect.center.dx, epsilon: 1),
      );

      final check = tester.getRect(find.byIcon(Icons.check));
      expect(check.right, lessThan(shortRect.left), reason: '对勾在文本左侧且不重叠');
    });

    testWidgets('展开与收回带缩放和淡入淡出动画，点击菜单项后收回并派发回调', (WidgetTester tester) async {
      var picked = false;
      await tester.pumpWidget(
        host(
          GlassMenuButton(
            icon: Icons.more_horiz,
            label: 'More',
            menuChildren: <Widget>[
              GlassMenuItemButton(
                label: 'Action A',
                onPressed: () => picked = true,
              ),
            ],
          ),
        ),
      );

      // 展开动画中途：菜单已挂载，透明度和缩放正在过渡中，且 GlassSurface / BackdropFilter
      // 外层不能套 Opacity（避免 OpacityLayer 隔断背景采样导致展开末尾跳变）。
      await tester.tap(find.byType(GlassMenuButton));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 80));
      expect(find.text('Action A'), findsOneWidget);
      final menuSurfaceFinder = find
          .ancestor(
            of: find.text('Action A'),
            matching: find.byType(GlassSurface),
          )
          .first;
      final openingSurface = tester.widget<GlassSurface>(menuSurfaceFinder);
      expect(openingSurface.opacity, greaterThan(0));
      expect(openingSurface.opacity, lessThan(1));
      expect(
        find.ancestor(of: menuSurfaceFinder, matching: find.byType(Opacity)),
        findsNothing,
        reason: '菜单玻璃外层不能套 Opacity，否则会隔断 BackdropFilter 读取背景',
      );
      final openingOpacity = tester.widget<Opacity>(
        find
            .ancestor(of: find.text('Action A'), matching: find.byType(Opacity))
            .first,
      );
      expect(openingOpacity.opacity, greaterThan(0));
      expect(openingOpacity.opacity, lessThan(1));

      await tester.pumpAndSettle();
      final openSurface = tester.widget<GlassSurface>(menuSurfaceFinder);
      expect(openSurface.opacity, 1.0);
      expect(
        find.ancestor(
          of: find.text('Action A'),
          matching: find.byType(Opacity),
        ),
        findsNothing,
        reason: '稳态不挂多余 Opacity 层',
      );

      // 点击菜单项：派发回调并播收回动画（中途仍在场，结束后卸载）。
      await tester.tap(find.text('Action A'));
      await tester.pump();
      expect(picked, isTrue);
      await tester.pump(const Duration(milliseconds: 50));
      expect(find.text('Action A'), findsOneWidget);
      final closingSurface = tester.widget<GlassSurface>(menuSurfaceFinder);
      expect(closingSurface.opacity, lessThan(1));
      expect(
        find.ancestor(of: menuSurfaceFinder, matching: find.byType(Opacity)),
        findsNothing,
      );
      final closingOpacity = tester.widget<Opacity>(
        find
            .ancestor(of: find.text('Action A'), matching: find.byType(Opacity))
            .first,
      );
      expect(closingOpacity.opacity, lessThan(1));

      await tester.pumpAndSettle();
      expect(find.text('Action A'), findsNothing);
    });

    testWidgets('墨水屏下菜单直接显隐，不播展开收回动画', (WidgetTester tester) async {
      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.eink(),
          home: Scaffold(
            body: Center(
              child: GlassMenuButton(
                icon: Icons.more_horiz,
                label: 'More',
                menuChildren: <Widget>[
                  GlassMenuItemButton(label: 'E-ink item', onPressed: () {}),
                ],
              ),
            ),
          ),
        ),
      );

      await tester.tap(find.byType(GlassMenuButton));
      await tester.pump();
      expect(find.text('E-ink item'), findsOneWidget);
      final openSurface = tester.widget<GlassSurface>(
        find
            .ancestor(
              of: find.text('E-ink item'),
              matching: find.byType(GlassSurface),
            )
            .first,
      );
      expect(openSurface.opacity, 1.0);

      await tester.tap(find.text('E-ink item'));
      await tester.pump();
      expect(find.text('E-ink item'), findsNothing);
    });
  });

  group('AppListGroup', () {
    testWidgets('墨水屏：纸底 + 墨框，没有阴影', (WidgetTester tester) async {
      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.eink(),
          home: const Scaffold(
            body: AppListGroup(
              header: 'Appearance',
              children: <Widget>[
                ListTile(title: Text('Theme')),
                ListTile(title: Text('Language')),
              ],
            ),
          ),
        ),
      );

      final group = tester.widget<Material>(
        find
            .descendant(
              of: find.byType(AppListGroup),
              matching: find.byType(Material),
            )
            .first,
      );
      final shape = group.shape as RoundedRectangleBorder;
      expect(shape.side.color, AppTheme.einkInk);
      expect(group.color, AppTheme.einkPaper);
      expect(group.elevation, 0);
    });
  });
}
