import 'package:flutter/services.dart';

/// 唤起 Android 系统安装器安装本地 APK 的结果。
sealed class ApkInstallResult {
  const ApkInstallResult();
}

/// 系统安装确认页已成功调起。
final class ApkInstallLaunched extends ApkInstallResult {
  const ApkInstallLaunched();
}

/// 缺少「安装未知应用」权限，已跳转到系统设置页等待用户授权。
final class ApkInstallPermissionRequired extends ApkInstallResult {
  const ApkInstallPermissionRequired();
}

enum ApkInstallFailureKind { unsupported, fileNotFound, invalidPath, ioError }

final class ApkInstallFailure extends ApkInstallResult {
  const ApkInstallFailure(this.kind, {this.message});

  final ApkInstallFailureKind kind;
  final String? message;
}

/// 应用自更新所需的最小平台能力抽象（ABI 探测、原生 SHA-256、APK 安装、外链打开）。
abstract interface class AppUpdaterPlatform {
  /// 当前构建与平台是否支持应用内 APK 安装（iOS 或 Google Play 渠道构建返回 `false`）。
  Future<bool> canInstallApk();

  /// 返回设备按优先级排序的原生 ABI 列表（如 `['arm64-v8a', 'armeabi-v7a']`）。
  Future<List<String>> getSupportedAbis();

  /// 流式计算本地文件的 SHA-256（小写 64 位十六进制）；不支持或失败时返回 `null`。
  Future<String?> computeFileSha256(String filePath);

  /// 通过 `FileProvider` 唤起 Android 系统安装器；权限未开时跳转到授权页。
  Future<ApkInstallResult> installApk(String filePath);

  /// 使用系统默认浏览器打开 `https://` 或 `http://` 链接。
  Future<bool> openExternalUrl(String url);
}

class ChannelAppUpdaterPlatform implements AppUpdaterPlatform {
  ChannelAppUpdaterPlatform({MethodChannel? channel})
    : _channel = channel ?? const MethodChannel(channelName);

  static const String channelName = 'yomu/app_updater';

  final MethodChannel _channel;

  @override
  Future<bool> canInstallApk() async {
    try {
      return await _channel.invokeMethod<bool>('canInstallApk') ?? false;
    } on MissingPluginException {
      return false;
    } on PlatformException {
      return false;
    }
  }

  @override
  Future<List<String>> getSupportedAbis() async {
    try {
      final raw = await _channel.invokeListMethod<Object?>('getSupportedAbis');
      if (raw == null) return const <String>[];
      return raw.whereType<String>().toList(growable: false);
    } on MissingPluginException {
      return const <String>[];
    } on PlatformException {
      return const <String>[];
    }
  }

  @override
  Future<String?> computeFileSha256(String filePath) async {
    try {
      final hash = await _channel.invokeMethod<String>(
        'computeFileSha256',
        <String, Object?>{'path': filePath},
      );
      if (hash == null || hash.isEmpty) return null;
      return hash.toLowerCase();
    } on MissingPluginException {
      return null;
    } on PlatformException {
      return null;
    }
  }

  @override
  Future<ApkInstallResult> installApk(String filePath) async {
    try {
      final status = await _channel.invokeMethod<String>(
        'installApk',
        <String, Object?>{'path': filePath},
      );
      return switch (status) {
        'launched' => const ApkInstallLaunched(),
        'permission_required' => const ApkInstallPermissionRequired(),
        _ => const ApkInstallFailure(ApkInstallFailureKind.unsupported),
      };
    } on MissingPluginException {
      return const ApkInstallFailure(ApkInstallFailureKind.unsupported);
    } on PlatformException catch (error) {
      final kind = switch (error.code) {
        'UNSUPPORTED' => ApkInstallFailureKind.unsupported,
        'FILE_NOT_FOUND' => ApkInstallFailureKind.fileNotFound,
        'INVALID_PATH' => ApkInstallFailureKind.invalidPath,
        _ => ApkInstallFailureKind.ioError,
      };
      return ApkInstallFailure(kind, message: error.message);
    }
  }

  @override
  Future<bool> openExternalUrl(String url) async {
    try {
      return await _channel.invokeMethod<bool>(
            'openExternalUrl',
            <String, Object?>{'url': url},
          ) ??
          false;
    } on MissingPluginException {
      return false;
    } on PlatformException {
      return false;
    }
  }
}
