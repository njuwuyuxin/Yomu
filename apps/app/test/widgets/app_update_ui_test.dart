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
    },
  );

  testWidgets(
    'shows update controls and opens AppUpdateDialog on GitHub build',
    (WidgetTester tester) async {
      final platform = _FakePlatform();
      await tester.pumpWidget(
        wrap(
          const SettingsAboutSection(),
          overrides: <Override>[
            selfUpdateEnabledProvider.overrideWithValue(true),
            updatePrefsStoreProvider.overrideWithValue(
              InMemoryUpdatePrefsStore(
                const UpdatePrefs(channel: UpdateChannel.prerelease),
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
      expect(find.text('Pre-release'), findsWidgets);
      expect(find.textContaining('0.3.0-rc.1'), findsWidgets);
      expect(find.byKey(const Key('update-install-action')), findsOneWidget);

      await tester.tap(find.byKey(const Key('update-open-browser')));
      await tester.pumpAndSettle();
      expect(platform.openedUrls, <String>[sampleRelease.releaseUrl]);
    },
  );
}

class _FakeRepo implements AppUpdateRepository {
  _FakeRepo(this.release);

  final AppReleaseInfo release;

  @override
  Future<void> cleanupOldApks({String? keepFilePath}) async {}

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
