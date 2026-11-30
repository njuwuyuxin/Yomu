import 'package:yomu/src/data/update/app_update_failure.dart';
import 'package:yomu_domain/yomu_domain.dart';
import 'package:yomu_platform/yomu_platform.dart';

enum AppUpdatePhase {
  idle,
  checking,
  upToDate,
  available,
  downloading,
  verifying,
  readyToInstall,
  permissionRequired,
  error,
}

class AppUpdateState {
  const AppUpdateState({
    this.phase = AppUpdatePhase.idle,
    this.autoCheckEnabled = true,
    this.channel = UpdateChannel.stable,
    this.channelSelectorUnlocked = false,
    this.canInstallInApp = false,
    this.availableRelease,
    this.selectedAsset,
    this.downloadedFilePath,
    this.downloadedVersion,
    this.receivedBytes = 0,
    this.totalBytes = -1,
    this.failure,
    this.shouldPresentDialog = false,
  });

  final AppUpdatePhase phase;
  final bool autoCheckEnabled;
  final UpdateChannel channel;
  final bool channelSelectorUnlocked;
  final bool canInstallInApp;
  final AppReleaseInfo? availableRelease;
  final UpdateApkAsset? selectedAsset;
  final String? downloadedFilePath;
  final String? downloadedVersion;
  final int receivedBytes;
  final int totalBytes;
  final AppUpdateFailure? failure;
  final bool shouldPresentDialog;

  bool get isBusy =>
      phase == AppUpdatePhase.checking ||
      phase == AppUpdatePhase.downloading ||
      phase == AppUpdatePhase.verifying;

  double? get downloadProgress =>
      totalBytes > 0 ? (receivedBytes / totalBytes).clamp(0.0, 1.0) : null;

  AppUpdateState copyWith({
    AppUpdatePhase? phase,
    bool? autoCheckEnabled,
    UpdateChannel? channel,
    bool? channelSelectorUnlocked,
    bool? canInstallInApp,
    Object? availableRelease = _unset,
    Object? selectedAsset = _unset,
    Object? downloadedFilePath = _unset,
    Object? downloadedVersion = _unset,
    int? receivedBytes,
    int? totalBytes,
    Object? failure = _unset,
    bool? shouldPresentDialog,
  }) => AppUpdateState(
    phase: phase ?? this.phase,
    autoCheckEnabled: autoCheckEnabled ?? this.autoCheckEnabled,
    channel: channel ?? this.channel,
    channelSelectorUnlocked:
        channelSelectorUnlocked ?? this.channelSelectorUnlocked,
    canInstallInApp: canInstallInApp ?? this.canInstallInApp,
    availableRelease: identical(availableRelease, _unset)
        ? this.availableRelease
        : availableRelease as AppReleaseInfo?,
    selectedAsset: identical(selectedAsset, _unset)
        ? this.selectedAsset
        : selectedAsset as UpdateApkAsset?,
    downloadedFilePath: identical(downloadedFilePath, _unset)
        ? this.downloadedFilePath
        : downloadedFilePath as String?,
    downloadedVersion: identical(downloadedVersion, _unset)
        ? this.downloadedVersion
        : downloadedVersion as String?,
    receivedBytes: receivedBytes ?? this.receivedBytes,
    totalBytes: totalBytes ?? this.totalBytes,
    failure: identical(failure, _unset)
        ? this.failure
        : failure as AppUpdateFailure?,
    shouldPresentDialog: shouldPresentDialog ?? this.shouldPresentDialog,
  );

  static const Object _unset = Object();
}

/// 将平台层 APK 安装结果映射为新的自更新状态。
AppUpdateState applyApkInstallResult(
  AppUpdateState current,
  ApkInstallResult installResult,
) => switch (installResult) {
  ApkInstallLaunched() => current.copyWith(
    phase: AppUpdatePhase.readyToInstall,
    failure: null,
  ),
  ApkInstallPermissionRequired() => current.copyWith(
    phase: AppUpdatePhase.permissionRequired,
    failure: const AppUpdateFailure(AppUpdateFailureKind.permissionRequired),
  ),
  ApkInstallFailure(:final kind, :final message) => current.copyWith(
    phase: AppUpdatePhase.error,
    failure: AppUpdateFailure(
      kind == ApkInstallFailureKind.unsupported
          ? AppUpdateFailureKind.unsupported
          : AppUpdateFailureKind.installFailed,
      detail: message,
    ),
  ),
};
