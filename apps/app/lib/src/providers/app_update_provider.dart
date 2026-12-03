import 'dart:async';
import 'dart:io';

import 'package:yomu/src/data/logging/app_logger.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:yomu/src/config/distribution_config.dart';
import 'package:yomu/src/data/update/app_update_failure.dart';
import 'package:yomu/src/data/update/app_update_repository.dart';
import 'package:yomu/src/data/update/update_prefs_store.dart';
import 'package:yomu/src/providers/app_info_provider.dart';
import 'package:yomu/src/providers/app_update_state.dart';
import 'package:yomu_domain/yomu_domain.dart';
import 'package:yomu_platform/yomu_platform.dart';

export 'app_update_state.dart';

/// 自更新总开关 Provider（默认读编译期 `YOMU_ENABLE_SELF_UPDATE`，单测与黄金图可覆写）。
final Provider<bool> selfUpdateEnabledProvider = Provider<bool>(
  (Ref ref) => kSelfUpdateEnabled,
);

final Provider<AppUpdaterPlatform> appUpdaterPlatformProvider =
    Provider<AppUpdaterPlatform>((Ref ref) => ChannelAppUpdaterPlatform());

final Provider<UpdatePrefsStore> updatePrefsStoreProvider =
    Provider<UpdatePrefsStore>((Ref ref) => SecureUpdatePrefsStore());

final Provider<AppUpdateRepository> appUpdateRepositoryProvider =
    Provider<AppUpdateRepository>(
      (Ref ref) => GitHubAppUpdateRepository(
        platform: ref.read(appUpdaterPlatformProvider),
      ),
    );

class AppUpdateController extends Notifier<AppUpdateState> {
  static const Duration _autoCleanupMinApkAge = Duration(minutes: 15);

  bool _autoCheckTouched = false;
  bool _channelTouched = false;
  bool _channelSelectorUnlockedTouched = false;
  bool _cancelRequested = false;
  bool _installing = false;
  Future<void>? _restoreFuture;

  @override
  AppUpdateState build() {
    if (ref.read(selfUpdateEnabledProvider)) {
      _restoreFuture = _restore();
    }
    return const AppUpdateState();
  }

  UpdatePrefsStore get _prefsStore => ref.read(updatePrefsStoreProvider);
  AppUpdaterPlatform get _platform => ref.read(appUpdaterPlatformProvider);
  AppUpdateRepository get _repository => ref.read(appUpdateRepositoryProvider);

  Future<void> _restore() async {
    final prefs = await _prefsStore.load();
    final canInstall = await _platform.canInstallApk();
    if (!ref.mounted) return;
    final unlocked = _channelSelectorUnlockedTouched
        ? state.channelSelectorUnlocked
        : prefs.channelSelectorUnlocked;
    final channel = _channelTouched
        ? state.channel
        : (unlocked ? prefs.channel : UpdateChannel.stable);
    state = state.copyWith(
      autoCheckEnabled: _autoCheckTouched ? null : prefs.autoCheckEnabled,
      channel: channel,
      channelSelectorUnlocked: unlocked,
      canInstallInApp: canInstall,
    );
  }

  void unlockChannelSelector() {
    if (!ref.read(selfUpdateEnabledProvider) || state.channelSelectorUnlocked) {
      return;
    }
    _channelSelectorUnlockedTouched = true;
    state = state.copyWith(channelSelectorUnlocked: true);
    unawaited(
      _prefsStore.update(
        (UpdatePrefs p) => p.copyWith(channelSelectorUnlocked: true),
      ),
    );
  }

  void setAutoCheckEnabled(bool enabled) {
    if (!ref.read(selfUpdateEnabledProvider)) return;
    _autoCheckTouched = true;
    state = state.copyWith(autoCheckEnabled: enabled);
    unawaited(
      _prefsStore.update(
        (UpdatePrefs p) => p.copyWith(
          autoCheckEnabled: enabled,
          snoozedUntilMs: enabled ? null : p.snoozedUntilMs,
        ),
      ),
    );
  }

  void setChannel(UpdateChannel channel) {
    if (!ref.read(selfUpdateEnabledProvider) || channel == state.channel)
      return;
    _channelTouched = true;
    state = state.copyWith(
      channel: channel,
      phase: AppUpdatePhase.idle,
      availableRelease: null,
      selectedAsset: null,
      failure: null,
    );
    unawaited(
      _prefsStore.update(
        (UpdatePrefs p) => p.copyWith(channel: channel, releasesApiEtag: null),
      ),
    );
  }

  void consumeDialogPrompt() {
    if (!state.shouldPresentDialog) return;
    state = state.copyWith(shouldPresentDialog: false);
  }

  Future<void> skipCurrentRelease() async {
    final release = state.availableRelease;
    if (release == null) return;
    await _prefsStore.update(
      (UpdatePrefs p) => p.copyWith(skippedVersion: release.version),
    );
    if (!ref.mounted) return;
    state = state.copyWith(shouldPresentDialog: false);
  }

  /// 暂停冷启动自动检查更新弹窗 7 天；手动在设置页检查更新不受影响。
  Future<void> snoozeAutoCheckPrompt({DateTime? now}) async {
    if (!ref.read(selfUpdateEnabledProvider)) return;
    final snoozeUntil = (now ?? DateTime.now()).toUtc().add(
      UpdateCheckPolicy.defaultSnoozeDuration,
    );
    state = state.copyWith(shouldPresentDialog: false);
    await _prefsStore.update(
      (UpdatePrefs p) =>
          p.copyWith(snoozedUntilMs: snoozeUntil.millisecondsSinceEpoch),
    );
  }

  void cancelDownload() {
    if (state.phase != AppUpdatePhase.downloading &&
        state.phase != AppUpdatePhase.verifying) {
      return;
    }
    _cancelRequested = true;
    state = state.copyWith(
      phase: AppUpdatePhase.available,
      receivedBytes: 0,
      totalBytes: -1,
      failure: null,
    );
  }

  Future<void> checkForUpdates({required bool manual, DateTime? now}) async {
    if (!ref.read(selfUpdateEnabledProvider) || state.isBusy) return;
    if (_restoreFuture != null) await _restoreFuture;
    if (!ref.mounted) return;

    final prefs = await _prefsStore.load();
    final checkTime = (now ?? DateTime.now()).toUtc();
    if (!manual) {
      if (!state.autoCheckEnabled) return;
      if (!UpdateCheckPolicy.shouldAutoCheck(
        now: checkTime,
        lastCheckedAt: prefs.lastCheckedAt,
        snoozedUntil: prefs.snoozedUntil,
      )) {
        return;
      }
      unawaited(
        _repository.cleanupOldApks(
          keepFilePath: state.downloadedFilePath,
          minFileAge: _autoCleanupMinApkAge,
        ),
      );
    }

    state = state.copyWith(phase: AppUpdatePhase.checking, failure: null);
    try {
      final appInfo = await ref.read(appInfoProvider.future);
      final channel = state.channel;
      final fetched = await _repository.fetchLatestRelease(
        channel: channel,
        etag: manual ? null : prefs.releasesApiEtag,
      );
      await _prefsStore.update(
        (UpdatePrefs p) => p.copyWith(
          lastCheckedAtMs: checkTime.millisecondsSinceEpoch,
          releasesApiEtag: fetched.etag ?? p.releasesApiEtag,
        ),
      );
      if (!ref.mounted) return;

      final candidate = fetched.release;
      if (fetched.notModified || candidate == null) {
        state = state.copyWith(
          phase: manual ? AppUpdatePhase.upToDate : AppUpdatePhase.idle,
          availableRelease: null,
          selectedAsset: null,
        );
        return;
      }

      final hasUpdate = UpdateCheckPolicy.isUpdateAvailable(
        currentVersion: appInfo.version,
        candidate: candidate,
        channel: channel,
        skippedVersion: manual ? null : prefs.skippedVersion,
      );
      if (!hasUpdate) {
        state = state.copyWith(
          phase: manual ? AppUpdatePhase.upToDate : AppUpdatePhase.idle,
          availableRelease: null,
          selectedAsset: null,
        );
        return;
      }

      final abis = await _platform.getSupportedAbis();
      final canInstall = await _platform.canInstallApk();
      if (!ref.mounted) return;
      final asset = candidate.selectAndroidAsset(abis);
      state = state.copyWith(
        phase: AppUpdatePhase.available,
        canInstallInApp: canInstall,
        availableRelease: candidate,
        selectedAsset: asset,
        shouldPresentDialog: true,
        failure: null,
      );
    } on AppUpdateFailure catch (failure) {
      AppLogger.instance.warning(
        'AppUpdateController',
        'check failed (${failure.kind.name})',
      );
      if (!ref.mounted) return;
      state = manual
          ? state.copyWith(phase: AppUpdatePhase.error, failure: failure)
          : state.copyWith(phase: AppUpdatePhase.idle);
    }
  }

  Future<void> downloadAndInstall() async {
    if (!ref.read(selfUpdateEnabledProvider)) return;
    if (state.phase == AppUpdatePhase.downloading ||
        state.phase == AppUpdatePhase.verifying ||
        _installing) {
      return;
    }
    final release = state.availableRelease;
    final asset = state.selectedAsset;
    if (release == null || !state.canInstallInApp) {
      state = state.copyWith(
        phase: AppUpdatePhase.error,
        failure: const AppUpdateFailure(AppUpdateFailureKind.unsupported),
      );
      return;
    }
    if (asset == null) {
      state = state.copyWith(
        phase: AppUpdatePhase.error,
        failure: const AppUpdateFailure(AppUpdateFailureKind.noCompatibleAsset),
      );
      return;
    }

    // 用户从「允许安装未知应用」系统页返回时，直接复用刚校验通过的 APK，无需重复下载。
    final cachedPath = state.downloadedFilePath;
    if (cachedPath != null &&
        state.downloadedVersion == release.version &&
        File(cachedPath).existsSync()) {
      await _launchInstaller(cachedPath);
      return;
    }

    _cancelRequested = false;
    state = state.copyWith(
      phase: AppUpdatePhase.downloading,
      receivedBytes: 0,
      totalBytes: asset.sizeBytes ?? -1,
      failure: null,
    );
    try {
      final path = await _repository.downloadAndVerifyApk(
        asset,
        onProgress: (int received, int total) {
          if (!ref.mounted || _cancelRequested) return;
          state = state.copyWith(receivedBytes: received, totalBytes: total);
        },
        isCancelled: () => _cancelRequested,
        onVerifying: () {
          if (!ref.mounted || _cancelRequested) return;
          state = state.copyWith(phase: AppUpdatePhase.verifying);
        },
      );
      if (!ref.mounted) return;
      state = state.copyWith(
        downloadedFilePath: path,
        downloadedVersion: release.version,
      );
      await _launchInstaller(path);
    } on AppUpdateFailure catch (failure) {
      if (!ref.mounted) return;
      if (failure.kind == AppUpdateFailureKind.cancelled) {
        state = state.copyWith(
          phase: AppUpdatePhase.available,
          receivedBytes: 0,
          totalBytes: -1,
          failure: null,
        );
        return;
      }
      state = state.copyWith(phase: AppUpdatePhase.error, failure: failure);
    }
  }

  Future<void> _launchInstaller(String filePath) async {
    if (_installing) return;
    _installing = true;
    try {
      final installResult = await _platform.installApk(filePath);
      if (!ref.mounted) return;
      state = applyApkInstallResult(state, installResult);
    } finally {
      _installing = false;
    }
  }

  Future<bool> openReleasePage() async {
    final url = state.availableRelease?.releaseUrl;
    final target = (url != null && url.isNotEmpty)
        ? url
        : 'https://github.com/$kUpdateRepoOwner/$kUpdateRepoName/releases';
    return _platform.openExternalUrl(target);
  }
}

final NotifierProvider<AppUpdateController, AppUpdateState> appUpdateProvider =
    NotifierProvider<AppUpdateController, AppUpdateState>(
      AppUpdateController.new,
    );
