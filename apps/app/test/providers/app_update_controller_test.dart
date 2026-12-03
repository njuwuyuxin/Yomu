import 'dart:async';
import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_test/flutter_test.dart';
import 'package:yomu/src/data/update/app_update_failure.dart';
import 'package:yomu/src/data/update/app_update_repository.dart';
import 'package:yomu/src/data/update/update_prefs_store.dart';
import 'package:yomu/src/providers/app_info_provider.dart';
import 'package:yomu/src/providers/app_update_provider.dart';
import 'package:yomu_domain/yomu_domain.dart';
import 'package:yomu_platform/yomu_platform.dart';

void main() {
  const validSha =
      'aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa';
  const releaseV030 = AppReleaseInfo(
    version: '0.3.0',
    tag: 'v0.3.0',
    isPrerelease: false,
    notes: '- New feature',
    releaseUrl: 'https://github.com/njuwuyuxin/Yomu/releases/tag/v0.3.0',
    androidAssets: <String, UpdateApkAsset>{
      'arm64-v8a': UpdateApkAsset(
        abi: 'arm64-v8a',
        url: 'https://example.com/yomu-arm64.apk',
        sha256: validSha,
        sizeBytes: 12000000,
      ),
    },
  );

  late Directory tempDir;

  setUp(() async {
    tempDir = await Directory.systemTemp.createTemp('yomu_update_ctrl_test_');
  });

  tearDown(() async {
    if (tempDir.existsSync()) await tempDir.delete(recursive: true);
  });

  test(
    'does nothing when selfUpdateEnabledProvider is false (Google Play)',
    () async {
      final repo = _StubUpdateRepository(
        result: const FetchReleaseResult(release: releaseV030),
      );
      final container = ProviderContainer(
        overrides: <Override>[
          selfUpdateEnabledProvider.overrideWithValue(false),
          updatePrefsStoreProvider.overrideWithValue(
            InMemoryUpdatePrefsStore(),
          ),
          appUpdateRepositoryProvider.overrideWithValue(repo),
          appUpdaterPlatformProvider.overrideWithValue(_StubUpdaterPlatform()),
          appInfoProvider.overrideWith(
            (Ref ref) async =>
                const AppInfo(version: '0.2.1', buildNumber: '3'),
          ),
        ],
      );
      addTearDown(container.dispose);

      await container
          .read(appUpdateProvider.notifier)
          .checkForUpdates(manual: true, now: DateTime.utc(2026, 12, 1));
      expect(repo.fetchCount, 0);
      expect(container.read(appUpdateProvider).phase, AppUpdatePhase.idle);
    },
  );

  test(
    'auto check respects cooldown and skippedVersion, fails silently',
    () async {
      final store = InMemoryUpdatePrefsStore(
        UpdatePrefs(
          autoCheckEnabled: true,
          skippedVersion: '0.3.0',
          lastCheckedAtMs: DateTime.utc(2026, 12, 1).millisecondsSinceEpoch,
        ),
      );
      final repo = _StubUpdateRepository(
        result: const FetchReleaseResult(release: releaseV030),
      );
      final container = ProviderContainer(
        overrides: <Override>[
          selfUpdateEnabledProvider.overrideWithValue(true),
          updatePrefsStoreProvider.overrideWithValue(store),
          appUpdateRepositoryProvider.overrideWithValue(repo),
          appUpdaterPlatformProvider.overrideWithValue(_StubUpdaterPlatform()),
          appInfoProvider.overrideWith(
            (Ref ref) async =>
                const AppInfo(version: '0.2.1', buildNumber: '3'),
          ),
        ],
      );
      addTearDown(container.dispose);

      // Within 24h cooldown -> skipped without hitting repo.
      await container
          .read(appUpdateProvider.notifier)
          .checkForUpdates(manual: false, now: DateTime.utc(2026, 12, 1, 12));
      expect(repo.fetchCount, 0);

      // After 24h cooldown -> hits repo, but suppressed because version is skipped.
      await container
          .read(appUpdateProvider.notifier)
          .checkForUpdates(manual: false, now: DateTime.utc(2026, 12, 2, 1));
      expect(repo.fetchCount, 1);
      expect(container.read(appUpdateProvider).phase, AppUpdatePhase.idle);
      expect(container.read(appUpdateProvider).shouldPresentDialog, isFalse);

      // Network error on auto check stays silent (idle, not error).
      repo.errorOnFetch = const AppUpdateFailure(AppUpdateFailureKind.network);
      await container
          .read(appUpdateProvider.notifier)
          .checkForUpdates(manual: false, now: DateTime.utc(2026, 12, 4, 1));
      expect(container.read(appUpdateProvider).phase, AppUpdatePhase.idle);

      // Manual check ignores skippedVersion and reports errors explicitly.
      await container
          .read(appUpdateProvider.notifier)
          .checkForUpdates(manual: true, now: DateTime.utc(2026, 12, 4, 2));
      expect(container.read(appUpdateProvider).phase, AppUpdatePhase.error);
      expect(
        container.read(appUpdateProvider).failure?.kind,
        AppUpdateFailureKind.network,
      );
    },
  );

  test(
    'downloads APK once, handles permission prompt, and reuses verified file',
    () async {
      final fakeApk = File('${tempDir.path}/yomu-update-arm64-v8a.apk')
        ..writeAsBytesSync(<int>[1, 2, 3, 4]);
      final repo = _StubUpdateRepository(
        result: const FetchReleaseResult(release: releaseV030),
        downloadedPath: fakeApk.path,
      );
      final platform = _StubUpdaterPlatform(
        installResults: <ApkInstallResult>[
          const ApkInstallPermissionRequired(),
          const ApkInstallLaunched(),
        ],
      );
      final container = ProviderContainer(
        overrides: <Override>[
          selfUpdateEnabledProvider.overrideWithValue(true),
          updatePrefsStoreProvider.overrideWithValue(
            InMemoryUpdatePrefsStore(),
          ),
          appUpdateRepositoryProvider.overrideWithValue(repo),
          appUpdaterPlatformProvider.overrideWithValue(platform),
          appInfoProvider.overrideWith(
            (Ref ref) async =>
                const AppInfo(version: '0.2.1', buildNumber: '3'),
          ),
        ],
      );
      addTearDown(container.dispose);

      final notifier = container.read(appUpdateProvider.notifier);
      await notifier.checkForUpdates(
        manual: true,
        now: DateTime.utc(2026, 12, 1),
      );
      expect(container.read(appUpdateProvider).phase, AppUpdatePhase.available);
      expect(container.read(appUpdateProvider).selectedAsset?.abi, 'arm64-v8a');

      // First tap: downloads + verifies + requests unknown-sources permission.
      await notifier.downloadAndInstall();
      expect(repo.downloadCount, 1);
      expect(
        container.read(appUpdateProvider).phase,
        AppUpdatePhase.permissionRequired,
      );

      // Second tap after returning from settings: reuses verified APK without re-downloading.
      await notifier.downloadAndInstall();
      expect(repo.downloadCount, 1);
      expect(
        container.read(appUpdateProvider).phase,
        AppUpdatePhase.readyToInstall,
      );
    },
  );

  test(
    'switching update channel resets state and clears cached ETag',
    () async {
      final store = InMemoryUpdatePrefsStore(
        const UpdatePrefs(
          channel: UpdateChannel.stable,
          releasesApiEtag: '"old-etag"',
        ),
      );
      final container = ProviderContainer(
        overrides: <Override>[
          selfUpdateEnabledProvider.overrideWithValue(true),
          updatePrefsStoreProvider.overrideWithValue(store),
          appUpdateRepositoryProvider.overrideWithValue(
            _StubUpdateRepository(result: const FetchReleaseResult()),
          ),
          appUpdaterPlatformProvider.overrideWithValue(_StubUpdaterPlatform()),
        ],
      );
      addTearDown(container.dispose);

      container
          .read(appUpdateProvider.notifier)
          .setChannel(UpdateChannel.prerelease);
      await Future<void>.delayed(Duration.zero);

      expect(
        container.read(appUpdateProvider).channel,
        UpdateChannel.prerelease,
      );
      expect(store.prefs.channel, UpdateChannel.prerelease);
      expect(store.prefs.releasesApiEtag, isNull);
    },
  );

  test('defaults to locked stable channel and persists unlockChannelSelector', () async {
    final store = InMemoryUpdatePrefsStore(
      const UpdatePrefs(
        channel: UpdateChannel.prerelease,
        channelSelectorUnlocked: false,
      ),
    );
    final repo = _StubUpdateRepository(
      result: const FetchReleaseResult(release: releaseV030),
    );
    final container = ProviderContainer(
      overrides: <Override>[
        selfUpdateEnabledProvider.overrideWithValue(true),
        updatePrefsStoreProvider.overrideWithValue(store),
        appUpdateRepositoryProvider.overrideWithValue(repo),
        appUpdaterPlatformProvider.overrideWithValue(_StubUpdaterPlatform()),
        appInfoProvider.overrideWith(
          (Ref ref) async => const AppInfo(version: '0.2.1', buildNumber: '3'),
        ),
      ],
    );
    addTearDown(container.dispose);

    // Even if persisted channel was prerelease while locked, checks use stable.
    await container
        .read(appUpdateProvider.notifier)
        .checkForUpdates(manual: true, now: DateTime.utc(2026, 12, 1));
    expect(container.read(appUpdateProvider).channelSelectorUnlocked, isFalse);
    expect(container.read(appUpdateProvider).channel, UpdateChannel.stable);
    expect(repo.lastChannel, UpdateChannel.stable);

    container.read(appUpdateProvider.notifier).unlockChannelSelector();
    await Future<void>.delayed(Duration.zero);

    expect(container.read(appUpdateProvider).channelSelectorUnlocked, isTrue);
    expect(store.prefs.channelSelectorUnlocked, isTrue);
  });

  test('UpdatePrefs.fromJson preserves legacy prerelease opt-in', () {
    final legacyStable = UpdatePrefs.fromJson(<String, Object?>{
      'channel': 'stable',
    });
    expect(legacyStable.channel, UpdateChannel.stable);
    expect(legacyStable.channelSelectorUnlocked, isFalse);

    final legacyPrerelease = UpdatePrefs.fromJson(<String, Object?>{
      'channel': 'prerelease',
    });
    expect(legacyPrerelease.channel, UpdateChannel.prerelease);
    expect(legacyPrerelease.channelSelectorUnlocked, isTrue);

    final explicitLocked = UpdatePrefs.fromJson(<String, Object?>{
      'channel': 'prerelease',
      'channelSelectorUnlocked': false,
    });
    expect(explicitLocked.channelSelectorUnlocked, isFalse);

    final roundTrip = UpdatePrefs.fromJson(
      UpdatePrefs(
        channel: UpdateChannel.stable,
        channelSelectorUnlocked: true,
        snoozedUntilMs: DateTime.utc(2026, 12, 8, 12).millisecondsSinceEpoch,
      ).toJson(),
    );
    expect(roundTrip.channel, UpdateChannel.stable);
    expect(roundTrip.channelSelectorUnlocked, isTrue);
    expect(roundTrip.snoozedUntil, DateTime.utc(2026, 12, 8, 12));
  });

  test('snoozeAutoCheckPrompt suppresses cold-start checks for 7 days while manual check still works', () async {
    final store = InMemoryUpdatePrefsStore();
    final repo = _StubUpdateRepository(
      result: const FetchReleaseResult(release: releaseV030),
    );
    final container = ProviderContainer(
      overrides: <Override>[
        selfUpdateEnabledProvider.overrideWithValue(true),
        updatePrefsStoreProvider.overrideWithValue(store),
        appUpdateRepositoryProvider.overrideWithValue(repo),
        appUpdaterPlatformProvider.overrideWithValue(_StubUpdaterPlatform()),
        appInfoProvider.overrideWith(
          (Ref ref) async => const AppInfo(version: '0.2.1', buildNumber: '3'),
        ),
      ],
    );
    addTearDown(container.dispose);

    final notifier = container.read(appUpdateProvider.notifier);
    final t0 = DateTime.utc(2026, 12, 1, 9);

    // Day 0 cold start finds an update and wants to present the dialog.
    await notifier.checkForUpdates(manual: false, now: t0);
    expect(repo.fetchCount, 1);
    expect(container.read(appUpdateProvider).shouldPresentDialog, isTrue);

    // User chooses "Don't prompt for 7 days".
    await notifier.snoozeAutoCheckPrompt(now: t0);
    expect(container.read(appUpdateProvider).shouldPresentDialog, isFalse);
    expect(store.prefs.snoozedUntil, t0.add(const Duration(days: 7)));

    // Day 2 & Day 6 cold starts are suppressed without hitting GitHub API.
    await notifier.checkForUpdates(
      manual: false,
      now: t0.add(const Duration(days: 2)),
    );
    await notifier.checkForUpdates(
      manual: false,
      now: t0.add(const Duration(days: 6, hours: 23)),
    );
    expect(repo.fetchCount, 1);

    // Manual check in Settings during the 7-day window still works and preserves snooze.
    await notifier.checkForUpdates(
      manual: true,
      now: t0.add(const Duration(days: 3)),
    );
    expect(repo.fetchCount, 2);
    expect(container.read(appUpdateProvider).phase, AppUpdatePhase.available);
    expect(store.prefs.snoozedUntil, t0.add(const Duration(days: 7)));

    // Still snoozed on Day 5 even though >24h passed since Day 3 manual check.
    await notifier.checkForUpdates(
      manual: false,
      now: t0.add(const Duration(days: 5)),
    );
    expect(repo.fetchCount, 2);

    // Day 7 exact expiry resumes automatic cold-start checks.
    await notifier.checkForUpdates(
      manual: false,
      now: t0.add(const Duration(days: 7)),
    );
    expect(repo.fetchCount, 3);
    expect(container.read(appUpdateProvider).shouldPresentDialog, isTrue);
  });

  test(
    'downloadAndInstall ignores concurrent taps while download is in progress',
    () async {
      final gate = Completer<void>();
      final repo = _StubUpdateRepository(
        result: const FetchReleaseResult(release: releaseV030),
        downloadGate: gate.future,
      );
      final container = ProviderContainer(
        overrides: <Override>[
          selfUpdateEnabledProvider.overrideWithValue(true),
          updatePrefsStoreProvider.overrideWithValue(
            InMemoryUpdatePrefsStore(),
          ),
          appUpdateRepositoryProvider.overrideWithValue(repo),
          appUpdaterPlatformProvider.overrideWithValue(_StubUpdaterPlatform()),
          appInfoProvider.overrideWith(
            (Ref ref) async =>
                const AppInfo(version: '0.2.1', buildNumber: '3'),
          ),
        ],
      );
      addTearDown(container.dispose);

      final notifier = container.read(appUpdateProvider.notifier);
      await notifier.checkForUpdates(
        manual: true,
        now: DateTime.utc(2026, 12, 1),
      );

      final first = notifier.downloadAndInstall();
      final second = notifier.downloadAndInstall();
      gate.complete();
      await Future.wait<void>(<Future<void>>[first, second]);

      expect(repo.downloadCount, 1);
    },
  );
}

class _StubUpdateRepository implements AppUpdateRepository {
  _StubUpdateRepository({
    required this.result,
    this.downloadedPath,
    this.downloadGate,
  });

  final FetchReleaseResult result;
  final String? downloadedPath;
  final Future<void>? downloadGate;
  AppUpdateFailure? errorOnFetch;
  UpdateChannel? lastChannel;
  int fetchCount = 0;
  int downloadCount = 0;

  @override
  Future<FetchReleaseResult> fetchLatestRelease({
    required UpdateChannel channel,
    String? etag,
  }) async {
    fetchCount++;
    lastChannel = channel;
    if (errorOnFetch != null) throw errorOnFetch!;
    return result;
  }

  @override
  Future<String> downloadAndVerifyApk(
    UpdateApkAsset asset, {
    required void Function(int receivedBytes, int totalBytes) onProgress,
    required bool Function() isCancelled,
    void Function()? onVerifying,
  }) async {
    downloadCount++;
    if (downloadGate != null) await downloadGate;
    onProgress(500, 1000);
    onVerifying?.call();
    return downloadedPath ?? '/tmp/yomu.apk';
  }

  @override
  Future<void> cleanupOldApks({
    String? keepFilePath,
    Duration? minFileAge,
  }) async {}
}

class _StubUpdaterPlatform implements AppUpdaterPlatform {
  _StubUpdaterPlatform({List<ApkInstallResult>? installResults})
    : _installResults =
          installResults ?? <ApkInstallResult>[const ApkInstallLaunched()];

  final List<ApkInstallResult> _installResults;
  int _installIndex = 0;

  @override
  Future<bool> canInstallApk() async => true;

  @override
  Future<String?> computeFileSha256(String filePath) async =>
      'aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa';

  @override
  Future<List<String>> getSupportedAbis() async => const <String>['arm64-v8a'];

  @override
  Future<ApkInstallResult> installApk(String filePath) async {
    final idx = _installIndex < _installResults.length
        ? _installIndex++
        : _installResults.length - 1;
    return _installResults[idx];
  }

  @override
  Future<bool> openExternalUrl(String url) async => true;
}
