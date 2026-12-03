import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:yomu/src/data/reader_prefs.dart';
import 'package:yomu/src/providers/reader_providers.dart';
import 'package:yomu/src/providers/source_scoped_providers.dart';
import 'package:yomu/src/widgets/reader_palette.dart';
import 'package:yomu/src/widgets/reader_tall_page_tile.dart';
import 'package:yomu/src/widgets/scoped_source_scope.dart';
import 'package:yomu_design_system/yomu_design_system.dart';
import 'package:yomu_domain/yomu_domain.dart';
import 'package:yomu_reader/yomu_reader.dart';

import 'support/fake_reader.dart';
import 'support/reader_harness.dart';

Uint8List _loadFixturePng() =>
    File('test/fixtures/pages/p1.png').readAsBytesSync();

const List<TallImageTile> _twoTiles = <TallImageTile>[
  TallImageTile(
    index: 0,
    srcTop: 0,
    srcBottom: 3000,
    totalWidth: 800,
    totalHeight: 6000,
  ),
  TallImageTile(
    index: 1,
    srcTop: 3000,
    srcBottom: 6000,
    totalWidth: 800,
    totalHeight: 6000,
  ),
];

void main() {
  testWidgets('纵向模式下超过 4096px 的超长条漫自动展开为分片纹理渲染', (WidgetTester tester) async {
    await pumpReader(
      tester,
      repository: FakeReaderRepository(
        pageCount: 2,
        pageSizes: const <({int width, int height})>[
          (width: 800, height: 12000),
          (width: 800, height: 1200),
        ],
      ),
      book: demoReaderBook(),
      settle: false,
      initialPrefs: const ReaderPrefs(
        global: ReaderConfig(mode: ReaderModeChoice.vertical),
      ),
    );
    await tester.pump();
    await tester.pump();

    // 真实异步分片解码需要 runAsync 等待帧解码完成。
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 300)),
    );
    await tester.pumpAndSettle();

    expect(find.byType(ReaderTallPageTile), findsWidgets);
    expect(find.byKey(const Key('reader-tall-tile-0-0')), findsOneWidget);
  });

  testWidgets('TallImageSliceCache LRU 淘汰后可重新解码且不破坏已克隆句柄', (
    WidgetTester tester,
  ) async {
    final png = _loadFixturePng();
    final cache = TallImageSliceCache(maxCachedPages: 2);
    addTearDown(cache.dispose);

    await tester.runAsync(() async {
      final p0 = await cache.acquire(
        pageIndex: 0,
        bytes: png,
        tiles: _twoTiles,
        tileIndex: 1,
        targetDecodeWidth: 64,
      );
      expect(p0.image, isNotNull);
      expect(p0.decodeFailed, isFalse);
      expect(cache.containsPage(0), isTrue);

      final p1 = await cache.acquire(
        pageIndex: 1,
        bytes: png,
        tiles: _twoTiles,
        tileIndex: 0,
        targetDecodeWidth: 64,
      );
      final p2 = await cache.acquire(
        pageIndex: 2,
        bytes: png,
        tiles: _twoTiles,
        tileIndex: 0,
        targetDecodeWidth: 64,
      );
      // 超过 maxCachedPages = 2 后第 0 页被淘汰，但调用方独立持有的 p0.image 仍合法。
      expect(cache.containsPage(0), isFalse);
      expect(cache.cachedPageCount, 2);
      expect(p0.image!.debugDisposed, isFalse);

      // 使用同一个 Uint8List 实例再次 acquire 第 0 页，必须重新解码成功。
      final p0Again = await cache.acquire(
        pageIndex: 0,
        bytes: png,
        tiles: _twoTiles,
        tileIndex: 1,
        targetDecodeWidth: 64,
      );
      expect(p0Again.image, isNotNull);
      expect(p0Again.decodeFailed, isFalse);
      expect(cache.containsPage(0), isTrue);

      p0.image!.dispose();
      p1.image!.dispose();
      p2.image!.dispose();
      p0Again.image!.dispose();
    });
  });

  testWidgets('分片缓存淘汰后回到该页（相同 Uint8List 实例且不触发 didUpdateWidget）仍正常渲染', (
    WidgetTester tester,
  ) async {
    final sharedBytes = _loadFixturePng();
    final cache = TallImageSliceCache(maxCachedPages: 2);
    addTearDown(cache.dispose);
    final repo = FakeReaderRepository(pageCount: 6);
    final tickProvider = NotifierProvider<_TickNotifier, int>(
      _TickNotifier.new,
    );

    late ProviderContainer container;
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          readerRepositoryForSourceProvider(kLocalSourceKey)
              .overrideWithValue(repo),
          readerPageImageProvider((
            sourceKey: kLocalSourceKey,
            bookId: 'b1',
            page: 1,
          )).overrideWith((Ref ref) async {
            ref.watch(tickProvider);
            return sharedBytes;
          }),
        ],
        child: MaterialApp(
          theme: AppTheme.light(),
          home: ScopedSourceScope(
            sourceKey: kLocalSourceKey,
            child: Consumer(
              builder: (BuildContext context, WidgetRef ref, Widget? child) {
                container = ProviderScope.containerOf(context);
                // 故意只挂载第 0 页的非首片（tile.index == 1），原 bug 会卡在 SizedBox.shrink()。
                return SizedBox(
                  width: 200,
                  height: 200,
                  child: ReaderTallPageTile(
                    sourceKey: kLocalSourceKey,
                    bookId: 'b1',
                    pageIndex: 0,
                    tile: _twoTiles[1],
                    allTiles: _twoTiles,
                    palette: ReaderPalette.of(isEink: false),
                    cache: cache,
                    targetDecodeWidth: 64,
                  ),
                );
              },
            ),
          ),
        ),
      ),
    );

    await tester.pump();
    await tester.pump();
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 200)),
    );
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('reader-tall-tile-0-1')), findsOneWidget);

    // 模拟用户往前翻超过 2 页，把第 0 页从缓存 LRU 中彻底淘汰。
    await tester.runAsync(() async {
      for (var p = 1; p <= 3; p++) {
        final r = await cache.acquire(
          pageIndex: p,
          bytes: sharedBytes,
          tiles: _twoTiles,
          tileIndex: 0,
          targetDecodeWidth: 64,
        );
        r.image?.dispose();
      }
    });
    expect(cache.containsPage(0), isFalse);

    // 触发同实例 bytes 重建（不走 didUpdateWidget 参数变化），已持有的克隆句柄不应崩且仍可见。
    container.read(tickProvider.notifier).bump();
    await tester.pump();
    expect(find.byKey(const Key('reader-tall-tile-0-1')), findsOneWidget);

    // 模拟组件滚出再滚回重新挂载：传入同一个 Uint8List 实例必须重新解码并恢复缓存。
    await tester.pumpWidget(const SizedBox.shrink());
    expect(cache.containsPage(0), isFalse);

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          readerRepositoryForSourceProvider(kLocalSourceKey)
              .overrideWithValue(repo),
          readerPageImageProvider((
            sourceKey: kLocalSourceKey,
            bookId: 'b1',
            page: 1,
          )).overrideWith((Ref ref) async => sharedBytes),
        ],
        child: MaterialApp(
          theme: AppTheme.light(),
          home: ScopedSourceScope(
            sourceKey: kLocalSourceKey,
            child: SizedBox(
              width: 200,
              height: 200,
              child: ReaderTallPageTile(
                sourceKey: kLocalSourceKey,
                bookId: 'b1',
                pageIndex: 0,
                tile: _twoTiles[1],
                allTiles: _twoTiles,
                palette: ReaderPalette.of(isEink: false),
                cache: cache,
                targetDecodeWidth: 64,
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pump();
    await tester.pump();
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 200)),
    );
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('reader-tall-tile-0-1')), findsOneWidget);
    expect(cache.containsPage(0), isTrue);
  });

  testWidgets('损坏图片字节解码失败返回 decodeFailed 而不崩溃', (WidgetTester tester) async {
    final broken = Uint8List.fromList(<int>[0, 1, 2, 3, 4, 5]);
    final cache = TallImageSliceCache(maxCachedPages: 2);
    addTearDown(cache.dispose);

    await tester.runAsync(() async {
      final result = await cache.acquire(
        pageIndex: 0,
        bytes: broken,
        tiles: _twoTiles,
        tileIndex: 0,
        targetDecodeWidth: 64,
      );
      expect(result.image, isNull);
      expect(result.decodeFailed, isTrue);
      expect(cache.containsPage(0), isFalse);
    });
  });
}

class _TickNotifier extends Notifier<int> {
  @override
  int build() => 0;

  void bump() => state++;
}
