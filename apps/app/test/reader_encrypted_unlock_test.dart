import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:yomu/l10n/app_localizations.dart';
import 'package:yomu/l10n/l10n.dart';
import 'package:yomu/src/data/shelf_failure.dart';
import 'package:yomu/src/providers/reader_providers.dart';
import 'package:yomu/src/widgets/reader_pages_gate.dart';
import 'package:yomu/src/widgets/reader_palette.dart';
import 'package:yomu_design_system/yomu_design_system.dart';
import 'package:yomu_domain/yomu_domain.dart';

void main() {
  group('ReaderPagesGate 加密漫画自动弹窗、错误重试与 Android < 15 提示', () {
    const query = (sourceKey: kLocalSourceKey, bookId: 'local:b_enc');

    Widget buildHarness({
      required List<Override> overrides,
      required Widget child,
    }) {
      return ProviderScope(
        overrides: overrides,
        child: MaterialApp(
          locale: const Locale('zh'),
          localizationsDelegates: appLocalizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          theme: AppTheme.light(),
          home: child,
        ),
      );
    }

    testWidgets('点进加密占位书自动弹密码框；输错提示重试不污染状态；取消停在解锁页；输对后打开正文', (
      WidgetTester tester,
    ) async {
      var unlocked = false;
      final attempted = <String>[];

      await tester.pumpWidget(
        buildHarness(
          overrides: <Override>[
            readerPagesProvider(query).overrideWith((Ref ref) async {
              if (!unlocked) throw const EncryptedArchiveFailure();
              return const <PageInfo>[
                PageInfo(number: 1, width: 800, height: 1200),
              ];
            }),
            readerAutoUnlockedHintProvider(query)
                .overrideWith((Ref ref) async => unlocked),
            unlockEncryptedBookProvider.overrideWithValue(({
              required String? sourceKey,
              required String bookId,
              required String password,
              bool saveToDictionary = false,
            }) async {
              attempted.add(password);
              if (password == '6491') {
                unlocked = true;
                return true;
              }
              return false;
            }),
          ],
          child: Consumer(
            builder: (BuildContext context, WidgetRef ref, Widget? _) {
              return ReaderPagesGate(
                pages: ref.watch(readerPagesProvider(query)),
                palette: ReaderPalette.of(isEink: false),
                autoUnlockBookQuery: query,
                onRetry: () => ref.invalidate(readerPagesProvider(query)),
                onUnlock: () => unlockEncryptedReaderBook(
                  context: context,
                  ref: ref,
                  bookQuery: query,
                  bookName: '野兽54.pdf',
                ),
                builder: (List<PageInfo> pages) => Scaffold(
                  body: Center(child: Text('OPENED:${pages.length}')),
                ),
              );
            },
          ),
        ),
      );

      // 首次进入自动弹出密码输入框
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('archive-password-dialog')), findsOneWidget);

      // 1) 输错密码：弹窗重新出现并显示错误文案
      await tester.enterText(
        find.byKey(const Key('archive-password-field')),
        '0000',
      );
      await tester.tap(find.byKey(const Key('archive-password-submit')));
      await tester.pumpAndSettle();
      expect(attempted, <String>['0000']);
      expect(find.byKey(const Key('archive-password-dialog')), findsOneWidget);
      expect(find.text('密码错误，请重试。'), findsOneWidget);

      // 2) 点取消：关闭弹窗停在加密引导页，不再循环重弹
      await tester.tap(find.byKey(const Key('archive-password-cancel')));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('archive-password-dialog')), findsNothing);
      expect(find.byKey(const Key('reader-unlock-button')), findsOneWidget);

      // 3) 手动点「解锁」并输入正确密码：立即进入正文
      await tester.tap(find.byKey(const Key('reader-unlock-button')));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('archive-password-dialog')), findsOneWidget);
      await tester.enterText(
        find.byKey(const Key('archive-password-field')),
        '6491',
      );
      await tester.tap(find.byKey(const Key('archive-password-submit')));
      await tester.pumpAndSettle();

      expect(attempted, <String>['0000', '6491']);
      expect(find.byKey(const Key('archive-password-dialog')), findsNothing);
      expect(find.text('OPENED:1'), findsOneWidget);
      // 本次通过弹窗手动解锁，不重复展示「已智能解锁加密漫画」气泡
      expect(find.byKey(const Key('reader-smart-unlock-bubble')), findsNothing);
    });

    testWidgets('自动解锁的加密漫画进入阅读器时在底部展示「已智能解锁加密漫画」气泡并自动淡出', (
      WidgetTester tester,
    ) async {
      await tester.pumpWidget(
        buildHarness(
          overrides: <Override>[
            readerPagesProvider(query).overrideWith(
              (Ref ref) async => const <PageInfo>[
                PageInfo(number: 1, width: 800, height: 1200),
              ],
            ),
            readerAutoUnlockedHintProvider(query)
                .overrideWith((Ref ref) async => true),
          ],
          child: Consumer(
            builder: (BuildContext context, WidgetRef ref, Widget? _) {
              return ReaderPagesGate(
                pages: ref.watch(readerPagesProvider(query)),
                palette: ReaderPalette.of(isEink: false),
                autoUnlockBookQuery: query,
                onRetry: () => ref.invalidate(readerPagesProvider(query)),
                builder: (List<PageInfo> pages) => Scaffold(
                  body: Center(child: Text('OPENED:${pages.length}')),
                ),
              );
            },
          ),
        ),
      );

      // 首帧以 opacity = 0 起步，淡入期间平滑过渡到 1.0，停留后对称淡出并卸载
      await tester.pump();
      await tester.pump();
      final initialSurface = tester.widget<GlassSurface>(
        find.byKey(const Key('reader-smart-unlock-bubble')),
      );
      expect(initialSurface.opacity, 0);

      // 首帧 postFrameCallback 启动淡入后，第 1 个 tick 锚定起点，120ms 后处于淡入中段
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 120));
      final enteringSurface = tester.widget<GlassSurface>(
        find.byKey(const Key('reader-smart-unlock-bubble')),
      );
      expect(enteringSurface.opacity, greaterThan(0));
      expect(enteringSurface.opacity, lessThan(1));

      await tester.pump(const Duration(milliseconds: 250));
      final shownSurface = tester.widget<GlassSurface>(
        find.byKey(const Key('reader-smart-unlock-bubble')),
      );
      expect(shownSurface.opacity, 1);
      expect(find.text('已智能解锁加密漫画'), findsOneWidget);

      // 超过展示时长后触发对称淡出，120ms 后处于淡出中段，最终卸载
      await tester.pump(const Duration(milliseconds: 2600));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 120));
      final exitingSurface = tester.widget<GlassSurface>(
        find.byKey(const Key('reader-smart-unlock-bubble')),
      );
      expect(exitingSurface.opacity, greaterThan(0));
      expect(exitingSurface.opacity, lessThan(1));

      await tester.pumpAndSettle();
      expect(find.byKey(const Key('reader-smart-unlock-bubble')), findsNothing);
    });

    testWidgets('未加密漫画进入阅读器不展示智能解锁气泡', (WidgetTester tester) async {
      await tester.pumpWidget(
        buildHarness(
          overrides: <Override>[
            readerPagesProvider(query).overrideWith(
              (Ref ref) async => const <PageInfo>[
                PageInfo(number: 1, width: 800, height: 1200),
              ],
            ),
            readerAutoUnlockedHintProvider(query)
                .overrideWith((Ref ref) async => false),
          ],
          child: Consumer(
            builder: (BuildContext context, WidgetRef ref, Widget? _) {
              return ReaderPagesGate(
                pages: ref.watch(readerPagesProvider(query)),
                palette: ReaderPalette.of(isEink: false),
                autoUnlockBookQuery: query,
                onRetry: () => ref.invalidate(readerPagesProvider(query)),
                builder: (List<PageInfo> pages) => Scaffold(
                  body: Center(child: Text('OPENED:${pages.length}')),
                ),
              );
            },
          ),
        ),
      );

      await tester.pumpAndSettle();
      expect(find.text('OPENED:1'), findsOneWidget);
      expect(find.byKey(const Key('reader-smart-unlock-bubble')), findsNothing);
    });

    testWidgets('Android < 15 加密 PDF 不弹密码框，直接展示系统版本限制提示', (
      WidgetTester tester,
    ) async {
      await tester.pumpWidget(
        buildHarness(
          overrides: <Override>[
            readerPagesProvider(query).overrideWith(
              (Ref ref) async => throw const EncryptedPdfUnsupportedFailure(),
            ),
          ],
          child: Consumer(
            builder: (BuildContext context, WidgetRef ref, Widget? _) {
              return ReaderPagesGate(
                pages: ref.watch(readerPagesProvider(query)),
                palette: ReaderPalette.of(isEink: false),
                onRetry: () => ref.invalidate(readerPagesProvider(query)),
                onUnlock: () => unlockEncryptedReaderBook(
                  context: context,
                  ref: ref,
                  bookQuery: query,
                  bookName: '野兽54.pdf',
                ),
                builder: (_) => const SizedBox.shrink(),
              );
            },
          ),
        ),
      );

      await tester.pumpAndSettle();
      expect(find.byKey(const Key('archive-password-dialog')), findsNothing);
      expect(find.byKey(const Key('reader-unlock-button')), findsNothing);
      // 文案不再把系统差异写死成 Android 15，只说明"这个系统不能解锁加密 PDF"。
      expect(find.text('这个系统不能解锁加密 PDF'), findsOneWidget);
      expect(find.textContaining('移除 PDF 密码'), findsOneWidget);
    });
  });
}
