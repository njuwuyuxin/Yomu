import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:yomu/src/data/logging/app_logger.dart';
import 'package:path_provider/path_provider.dart';
import 'package:yomu/src/config/distribution_config.dart';
import 'package:yomu/src/data/update/app_update_failure.dart';
import 'package:yomu/src/data/update/update_http_client.dart';
import 'package:yomu_domain/yomu_domain.dart';
import 'package:yomu_platform/yomu_platform.dart';

/// 拉取最新版本的结果（附带可选 ETag，供 Pre-release 通道下次复用 304）。
class FetchReleaseResult {
  const FetchReleaseResult({this.release, this.etag, this.notModified = false});

  final AppReleaseInfo? release;
  final String? etag;
  final bool notModified;
}

/// 纯 GitHub 零服务器更新仓库：
/// - 稳定版通道直接拉取 `releases/latest/download/update-manifest.json`（走 CDN，无 API 限流）；
/// - Pre-release 通道查询 GitHub Releases API（带 ETag 缓存），优先解析该版本附带的
///   `update-manifest.json`，老版本自动回退解析 release 资产 + `SHA256SUMS.txt`；
/// - 应用内流式下载 APK 到 `cacheDir/updates/`，并强制进行原生 SHA-256 校验。
abstract interface class AppUpdateRepository {
  Future<FetchReleaseResult> fetchLatestRelease({
    required UpdateChannel channel,
    String? etag,
  });

  Future<String> downloadAndVerifyApk(
    UpdateApkAsset asset, {
    required void Function(int receivedBytes, int totalBytes) onProgress,
    required bool Function() isCancelled,
    void Function()? onVerifying,
  });

  Future<void> cleanupOldApks({String? keepFilePath, Duration? minFileAge});
}

class GitHubAppUpdateRepository implements AppUpdateRepository {
  GitHubAppUpdateRepository({
    required AppUpdaterPlatform platform,
    String repoOwner = kUpdateRepoOwner,
    String repoName = kUpdateRepoName,
    UpdateHttpTransport? transport,
    HttpClient Function()? httpClientFactory,
    Future<Directory> Function()? tempDirProvider,
    DateTime Function()? clock,
    Uri? stableManifestUriOverride,
    Uri? releasesApiUriOverride,
  }) : _platform = platform,
       _repoOwner = repoOwner,
       _repoName = repoName,
       _transport =
           transport ??
           UpdateHttpTransport(httpClientFactory: httpClientFactory),
       _tempDirProvider = tempDirProvider ?? getTemporaryDirectory,
       _clock = clock ?? DateTime.now,
       _stableManifestUriOverride = stableManifestUriOverride,
       _releasesApiUriOverride = releasesApiUriOverride;

  final AppUpdaterPlatform _platform;
  final String _repoOwner;
  final String _repoName;
  final UpdateHttpTransport _transport;
  final Future<Directory> Function() _tempDirProvider;
  final DateTime Function() _clock;
  final Uri? _stableManifestUriOverride;
  final Uri? _releasesApiUriOverride;
  final Set<String> _activePaths = <String>{};
  Future<void> _downloadQueue = Future<void>.value();
  int _downloadSeq = 0;

  Uri get _stableManifestUri =>
      _stableManifestUriOverride ??
      Uri.parse(
        'https://github.com/$_repoOwner/$_repoName/releases/latest/download/update-manifest.json',
      );

  Uri get _releasesApiUri =>
      _releasesApiUriOverride ??
      Uri.parse(
        'https://api.github.com/repos/$_repoOwner/$_repoName/releases?per_page=10',
      );

  @override
  Future<FetchReleaseResult> fetchLatestRelease({
    required UpdateChannel channel,
    String? etag,
  }) => switch (channel) {
    UpdateChannel.stable => _fetchStableManifest(),
    UpdateChannel.prerelease => _fetchPrereleaseAware(etag: etag),
  };

  Future<FetchReleaseResult> _fetchStableManifest() async {
    final response = await _transport.getText(_stableManifestUri);
    if (response.statusCode == HttpStatus.notFound) {
      return const FetchReleaseResult();
    }
    if (response.statusCode != HttpStatus.ok) {
      throw AppUpdateFailure(
        AppUpdateFailureKind.network,
        detail: 'HTTP ${response.statusCode}',
      );
    }
    return FetchReleaseResult(release: _decodeManifest(response.body));
  }

  Future<FetchReleaseResult> _fetchPrereleaseAware({String? etag}) async {
    final headers = <String, String>{
      'Accept': 'application/vnd.github+json',
      if (etag != null && etag.isNotEmpty) 'If-None-Match': etag,
    };
    final response = await _transport.getText(
      _releasesApiUri,
      headers: headers,
    );
    if (response.statusCode == HttpStatus.notModified) {
      return FetchReleaseResult(etag: response.etag ?? etag, notModified: true);
    }
    if (response.statusCode == HttpStatus.forbidden &&
        response.rateLimitRemaining == 0) {
      throw const AppUpdateFailure(AppUpdateFailureKind.rateLimited);
    }
    if (response.statusCode == HttpStatus.notFound) {
      return const FetchReleaseResult();
    }
    if (response.statusCode != HttpStatus.ok) {
      throw AppUpdateFailure(
        AppUpdateFailureKind.network,
        detail: 'HTTP ${response.statusCode}',
      );
    }

    final bestRaw = _selectHighestRelease(response.body);
    if (bestRaw == null) {
      return FetchReleaseResult(etag: response.etag);
    }

    final manifestUrl = _findAssetUrl(bestRaw, 'update-manifest.json');
    if (manifestUrl != null) {
      final manifestResp = await _transport.getText(Uri.parse(manifestUrl));
      if (manifestResp.statusCode == HttpStatus.ok) {
        return FetchReleaseResult(
          release: _decodeManifest(manifestResp.body),
          etag: response.etag,
        );
      }
    }

    var shaMap = const <String, String>{};
    final shaUrl = _findAssetUrl(bestRaw, 'SHA256SUMS.txt');
    if (shaUrl != null) {
      final shaResp = await _transport.getText(Uri.parse(shaUrl));
      if (shaResp.statusCode == HttpStatus.ok) {
        shaMap = UpdateManifestParser.parseSha256Sums(shaResp.body);
      }
    }
    final fallback = UpdateManifestParser.parseGitHubReleaseJson(
      bestRaw,
      sha256ByFileName: shaMap,
    );
    if (fallback == null) {
      throw const AppUpdateFailure(AppUpdateFailureKind.parseFailed);
    }
    return FetchReleaseResult(release: fallback, etag: response.etag);
  }

  @override
  Future<String> downloadAndVerifyApk(
    UpdateApkAsset asset, {
    required void Function(int receivedBytes, int totalBytes) onProgress,
    required bool Function() isCancelled,
    void Function()? onVerifying,
  }) {
    final previous = _downloadQueue;
    final gate = Completer<void>();
    _downloadQueue = gate.future;
    return () async {
      await previous;
      try {
        return await _downloadAndVerifyApkLocked(
          asset,
          onProgress: onProgress,
          isCancelled: isCancelled,
          onVerifying: onVerifying,
        );
      } finally {
        gate.complete();
      }
    }();
  }

  Future<String> _downloadAndVerifyApkLocked(
    UpdateApkAsset asset, {
    required void Function(int receivedBytes, int totalBytes) onProgress,
    required bool Function() isCancelled,
    void Function()? onVerifying,
  }) async {
    final uri = Uri.tryParse(asset.url);
    if (uri == null || (uri.scheme != 'https' && uri.scheme != 'http')) {
      throw const AppUpdateFailure(AppUpdateFailureKind.parseFailed);
    }

    final updatesDir = await _ensureUpdatesDir();
    final safeAbi = asset.abi.replaceAll(RegExp(r'[^A-Za-z0-9._-]'), '_');
    final finalFile = File('${updatesDir.path}/yomu-update-$safeAbi.apk');
    final seq = ++_downloadSeq;
    final partFile = File('${finalFile.path}.$seq.part');
    final finalAbs = finalFile.absolute.path;
    final partAbs = partFile.absolute.path;
    _activePaths
      ..add(finalAbs)
      ..add(partAbs);
    try {
      await _deleteQuietly(partFile);

      await _transport.downloadToFile(
        uri,
        partFile,
        fallbackSizeBytes: asset.sizeBytes,
        onProgress: onProgress,
        isCancelled: isCancelled,
      );

      if (isCancelled()) {
        await _deleteQuietly(partFile);
        throw const AppUpdateFailure(AppUpdateFailureKind.cancelled);
      }

      onVerifying?.call();
      final actualHash = await _platform.computeFileSha256(partFile.path);
      if (actualHash == null ||
          actualHash.toLowerCase() != asset.sha256.toLowerCase()) {
        await _deleteQuietly(partFile);
        throw const AppUpdateFailure(AppUpdateFailureKind.checksumMismatch);
      }

      await _deleteQuietly(finalFile);
      await partFile.rename(finalFile.path);
      return finalFile.path;
    } on Object {
      await _deleteQuietly(partFile);
      rethrow;
    } finally {
      _activePaths
        ..remove(partAbs)
        ..remove(finalAbs);
    }
  }

  @override
  Future<void> cleanupOldApks({
    String? keepFilePath,
    Duration? minFileAge,
  }) async {
    try {
      final tempDir = await _tempDirProvider();
      final updatesDir = Directory('${tempDir.path}/updates');
      if (!updatesDir.existsSync()) return;
      final keepAbs = keepFilePath == null
          ? null
          : File(keepFilePath).absolute.path;
      final now = _clock();
      await for (final entity in updatesDir.list()) {
        if (entity is! File) continue;
        final abs = entity.absolute.path;
        if (keepAbs != null && abs == keepAbs) continue;
        if (_activePaths.contains(abs)) continue;
        if (minFileAge != null) {
          final stat = await entity.stat();
          if (now.difference(stat.modified) < minFileAge) continue;
        }
        await _deleteQuietly(entity);
      }
    } on Exception catch (error) {
      AppLogger.instance.warning(
        'GitHubAppUpdateRepository',
        'cleanup skipped',
        error: error,
      );
    }
  }

  Future<Directory> _ensureUpdatesDir() async {
    final tempDir = await _tempDirProvider();
    final dir = Directory('${tempDir.path}/updates');
    if (!dir.existsSync()) await dir.create(recursive: true);
    return dir;
  }

  Map<String, Object?>? _selectHighestRelease(String body) {
    final Object? decoded;
    try {
      decoded = jsonDecode(body);
    } on FormatException catch (error) {
      throw AppUpdateFailure(
        AppUpdateFailureKind.parseFailed,
        detail: error.message,
      );
    }
    if (decoded is! List) {
      throw const AppUpdateFailure(AppUpdateFailureKind.parseFailed);
    }
    Map<String, Object?>? bestRaw;
    SemanticVersion? bestVersion;
    for (final item in decoded) {
      if (item is! Map) continue;
      final map = Map<String, Object?>.from(item);
      if (map['draft'] == true) continue;
      final rawTag = map['tag_name'];
      if (rawTag is! String) continue;
      final parsed = SemanticVersion.tryParse(rawTag);
      if (parsed == null) continue;
      if (bestVersion == null || parsed.compareTo(bestVersion) > 0) {
        bestVersion = parsed;
        bestRaw = map;
      }
    }
    return bestRaw;
  }

  AppReleaseInfo _decodeManifest(String body) {
    final Object? decoded;
    try {
      decoded = jsonDecode(body);
    } on FormatException catch (error) {
      throw AppUpdateFailure(
        AppUpdateFailureKind.parseFailed,
        detail: error.message,
      );
    }
    if (decoded is! Map<String, Object?>) {
      throw const AppUpdateFailure(AppUpdateFailureKind.parseFailed);
    }
    final release = UpdateManifestParser.parseManifestJson(decoded);
    if (release == null) {
      throw const AppUpdateFailure(AppUpdateFailureKind.parseFailed);
    }
    return release;
  }

  String? _findAssetUrl(Map<String, Object?> releaseJson, String assetName) {
    final rawAssets = releaseJson['assets'];
    if (rawAssets is! List) return null;
    for (final item in rawAssets) {
      if (item is! Map) continue;
      if (item['name'] == assetName && item['browser_download_url'] is String) {
        final url = (item['browser_download_url']! as String).trim();
        if (url.isNotEmpty) return url;
      }
    }
    return null;
  }

  Future<void> _deleteQuietly(File file) async {
    try {
      if (file.existsSync()) await file.delete();
    } on IOException catch (error) {
      AppLogger.instance.warning(
        'GitHubAppUpdateRepository',
        'delete failed',
        error: error,
      );
    }
  }
}
