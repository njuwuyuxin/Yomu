import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:yomu/l10n/app_localizations.dart';
import 'package:yomu/l10n/l10n.dart';
import 'package:yomu/src/data/update/app_update_repository.dart';
import 'package:yomu/src/data/update/update_prefs_store.dart';
import 'package:yomu/src/providers/app_info_provider.dart';
import 'package:yomu/src/providers/app_update_provider.dart';
import 'package:yomu/src/widgets/app_update_dialog.dart';
import 'package:yomu/src/widgets/settings_update_section.dart';
import 'package:yomu_design_system/yomu_design_system.dart';
import 'package:yomu_domain/yomu_domain.dart';
import 'package:yomu_platform/yomu_platform.dart';

void main() {
  const sampleRelease = AppReleaseInfo(
    version: '0.3.0-rc.1',
    tag: 'v0.3.0-rc.1',
    isPrerelease: true,
    notes: '- Added pre-release update channel\n- SHA-256 verification',
    releaseUrl: 'https://github.com/njuwuyuxin/Yomu/releases/tag/v0.3.0-rc.1',
    androidAssets: <String, UpdateApkAsset>{
      'arm64-v8a': UpdateApkAsset(
        abi: 'arm64-v8a',
        url: 'https://example.com/yomu-rc.apk',
        sha256:
            'aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa',
        sizeBytes: 24 * 1024 * 1024,
      ),
    },
  );

  Widget wrap(Widget child, {required List<Override> overrides}) =>
      ProviderScope(
        overrides: overrides,
        child: MaterialApp(
          locale: const Locale('en'),
          localizationsDelegates: appLocalizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          theme: AppTheme.light(),
          home: Scaffold(body: ListView(children: <Widget>[child])),
        ),
      );

  testWidgets(
    'hides all update controls when selfUpdateEnabled is false (Google Play)',
    (WidgetTester tester) async {
      await tester.pumpWidget(
        wrap(
          const SettingsAboutSection(),
          overrides: <Override>[
            selfUpdateEnabledProvider.overrideWithValue(false),
            appInfoProvider.overrideWith(
              (Ref ref) async =>
                  const AppInfo(version: '0.2.1', buildNumber: '3'),
            ),
          ],
        ),
      );
      await tester.pumpAndSettle();

      expect(find.byKey(const Key('settings-version')), findsOneWidget);
      expect(find.byKey(const Key('settings-licenses')), findsOneWidget);
      expect(find.byKey(const Key('settings-check-updates')), findsNothing);
      expect(
        find.byKey(const Key('settings-auto-check-updates')),
        findsNothing,
      );
      expect(find.byKey(const Key('settings-update-channel')), findsNothing);

      // Tapping version 5 times on Google Play build does not unlock channel.
      for (var i = 0; i < 5; i++) {
        await tester.tap(find.byKey(const Key('settings-version')));
        await tester.pump();
      }
      expect(find.byKey(const Key('settings-update-channel')), findsNothing);
    },
  );

  testWidgets(
    'hides update channel by default and unlocks after 5 consecutive version taps',
    (WidgetTester tester) async {
      final store = InMemoryUpdatePrefsStore();
      await tester.pumpWidget(
        wrap(
          const SettingsAboutSection(),
          overrides: <Override>[
            selfUpdateEnabledProvider.overrideWithValue(true),
            updatePrefsStoreProvider.overrideWithValue(store),
            appUpdaterPlatformProvider.overrideWithValue(_FakePlatform()),
            appUpdateRepositoryProvider.overrideWithValue(
              _FakeRepo(sampleRelease),
            ),
            appInfoProvider.overrideWith(
              (Ref ref) async =>
                  const AppInfo(version: '0.2.1', buildNumber: '3'),
            ),
          ],
        ),
      );
      await tester.pumpAndSettle();

      expect(find.byKey(const Key('settings-check-updates')), findsOneWidget);
      expect(
        find.byKey(const Key('settings-auto-check-updates')),
        findsOneWidget,
      );
      expect(find.byKey(const Key('settings-update-channel')), findsNothing);

      final versionTile = find.byKey(const Key('settings-version'));

      // Tap 1: silent so accidental taps are imperceptible.
      await tester.tap(versionTile);
      await tester.pump();
      expect(find.byType(SnackBar), findsNothing);
      expect(find.byKey(const Key('settings-update-channel')), findsNothing);

      // Taps 2..4: show countdown hints without unlocking yet.
      await tester.tap(versionTile);
      await tester.pump();
      expect(find.text('3 more taps to unlock update channel'), findsOneWidget);
      await tester.tap(versionTile);
      await tester.pump();
      expect(find.text('2 more taps to unlock update channel'), findsOneWidget);
      await tester.tap(versionTile);
      await tester.pump();
      expect(find.text('1 more tap to unlock update channel'), findsOneWidget);
      expect(find.byKey(const Key('settings-update-channel')), findsNothing);

      // Waiting past the consecutive-tap window resets the counter.
      await tester.pump(const Duration(seconds: 3));
      await tester.tap(versionTile);
      await tester.pump();
      expect(find.byKey(const Key('settings-update-channel')), findsNothing);

      // Complete 4 more rapid taps (5 consecutive total) to unlock.
      for (var i = 0; i < 4; i++) {
        await tester.tap(versionTile);
        await tester.pump();
      }
      await tester.pumpAndSettle();

      expect(find.byKey(const Key('settings-update-channel')), findsOneWidget);
      expect(find.text('Update channel settings unlocked'), findsOneWidget);
      expect(store.prefs.channelSelectorUnlocked, isTrue);
      expect(store.prefs.channel, UpdateChannel.stable);

      // Switch to Pre-release once unlocked.
      await tester.tap(find.text('Pre-release'));
      await tester.pumpAndSettle();
      expect(store.prefs.channel, UpdateChannel.prerelease);

      // Tapping version again reports already unlocked.
      await tester.tap(versionTile);
      await tester.pump();
      expect(
        find.text('Update channel settings are already unlocked'),
        findsOneWidget,
      );
    },
  );

  testWidgets(
    'shows unlocked update channel and opens AppUpdateDialog on GitHub build',
    (WidgetTester tester) async {
      final platform = _FakePlatform();
      await tester.pumpWidget(
        wrap(
          const SettingsAboutSection(),
          overrides: <Override>[
            selfUpdateEnabledProvider.overrideWithValue(true),
            updatePrefsStoreProvider.overrideWithValue(
              InMemoryUpdatePrefsStore(
                const UpdatePrefs(
                  channel: UpdateChannel.prerelease,
                  channelSelectorUnlocked: true,
                ),
              ),
            ),
            appUpdaterPlatformProvider.overrideWithValue(platform),
            appUpdateRepositoryProvider.overrideWithValue(
              _FakeRepo(sampleRelease),
            ),
            appInfoProvider.overrideWith(
              (Ref ref) async =>
                  const AppInfo(version: '0.2.1', buildNumber: '3'),
            ),
          ],
        ),
      );
      await tester.pumpAndSettle();

      expect(find.byKey(const Key('settings-check-updates')), findsOneWidget);
      expect(
        find.byKey(const Key('settings-auto-check-updates')),
        findsOneWidget,
      );
      expect(find.byKey(const Key('settings-update-channel')), findsOneWidget);

      await tester.tap(find.byKey(const Key('settings-check-updates')));
      await tester.pumpAndSettle();

      expect(find.byKey(const Key('update-dialog')), findsOneWidget);
      expect(find.byKey(const Key('update-snooze-7d')), findsNothing);
      expect(find.text('Pre-release'), findsWidgets);
      expect(find.textContaining('0.3.0-rc.1'), findsWidgets);
      expect(find.byKey(const Key('update-install-action')), findsOneWidget);

      await tester.tap(find.byKey(const Key('update-open-browser')));
      await tester.pumpAndSettle();
      expect(platform.openedUrls, <String>[sampleRelease.releaseUrl]);
    },
  );

  testWidgets(
    'cold-start update dialog snoozes for 7 days and shows manual-check notice dialog',
    (WidgetTester tester) async {
      const stableRelease = AppReleaseInfo(
        version: '0.3.0',
        tag: 'v0.3.0',
        isPrerelease: false,
        notes: '- Rapid iteration build',
        releaseUrl: 'https://github.com/njuwuyuxin/Yomu/releases/tag/v0.3.0',
        androidAssets: <String, UpdateApkAsset>{
          'arm64-v8a': UpdateApkAsset(
            abi: 'arm64-v8a',
            url: 'https://example.com/yomu.apk',
            sha256: 'aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa',
            sizeBytes: 24 * 1024 * 1024,
          ),
        },
      );
      final store = InMemoryUpdatePrefsStore();
      await tester.pumpWidget(
        ProviderScope(
          overrides: <Override>[
            selfUpdateEnabledProvider.overrideWithValue(true),
            updatePrefsStoreProvider.overrideWithValue(store),
            appUpdaterPlatformProvider.overrideWithValue(_FakePlatform()),
            appUpdateRepositoryProvider.overrideWithValue(
              _FakeRepo(stableRelease),
            ),
            appInfoProvider.overrideWith(
              (Ref ref) async =>
                  const AppInfo(version: '0.2.1', buildNumber: '3'),
            ),
          ],
          child: MaterialApp(
            locale: const Locale('zh'),
            localizationsDelegates: appLocalizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            theme: AppTheme.light(),
            home: const _ColdStartDialogHost(),
          ),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(const Key('open-cold-start-dialog')));
      await tester.pumpAndSettle();

      expect(find.byKey(const Key('update-dialog')), findsOneWidget);
      expect(find.byKey(const Key('update-snooze-7d')), findsOneWidget);
      expect(find.text('七天内不提示新版本'), findsOneWidget);

      await tester.tap(find.byKey(const Key('update-snooze-7d')));
      await tester.pumpAndSettle();

      expect(find.byKey(const Key('update-dialog')), findsNothing);
      expect(
        find.byKey(const Key('update-snoozed-notice-dialog')),
        findsOneWidget,
      );
      expect(find.text('仍可在设置页面手动检查更新。'), findsOneWidget);
      expect(store.prefs.snoozedUntil, isNotNull);

      await tester.tap(find.byKey(const Key('update-snoozed-notice-confirm')));
      await tester.pumpAndSettle();
      expect(
        find.byKey(const Key('update-snoozed-notice-dialog')),
        findsNothing,
      );
    },
  );
}

class _ColdStartDialogHost extends ConsumerWidget {
  const _ColdStartDialogHost();

  @override
  Widget build(BuildContext context, WidgetRef ref) => Scaffold(
    body: Center(
      child: ElevatedButton(
        key: const Key('open-cold-start-dialog'),
        onPressed: () async {
          await ref
              .read(appUpdateProvider.notifier)
              .checkForUpdates(manual: false, now: DateTime.utc(2026, 12, 1));
          if (!context.mounted) return;
          await showAppUpdateDialog(context, showSnoozeOption: true);
        },
        child: const Text('Open'),
      ),
    ),
  );
}

class _FakeRepo implements AppUpdateRepository {
  _FakeRepo(this.release);

  final AppReleaseInfo release;

  @override
  Future<void> cleanupOldApks({
    String? keepFilePath,
    Duration? minFileAge,
  }) async {}

  @override
  Future<String> downloadAndVerifyApk(
    UpdateApkAsset asset, {
    required void Function(int receivedBytes, int totalBytes) onProgress,
    required bool Function() isCancelled,
    void Function()? onVerifying,
  }) async => '/tmp/fake.apk';

  @override
  Future<FetchReleaseResult> fetchLatestRelease({
    required UpdateChannel channel,
    String? etag,
  }) async => FetchReleaseResult(release: release);
}

class _FakePlatform implements AppUpdaterPlatform {
  final List<String> openedUrls = <String>[];

  @override
  Future<bool> canInstallApk() async => true;

  @override
  Future<String?> computeFileSha256(String filePath) async =>
      'aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa';

  @override
  Future<List<String>> getSupportedAbis() async => const <String>['arm64-v8a'];

  @override
  Future<ApkInstallResult> installApk(String filePath) async =>
      const ApkInstallLaunched();

  @override
  Future<bool> openExternalUrl(String url) async {
    openedUrls.add(url);
    return true;
  }
}
