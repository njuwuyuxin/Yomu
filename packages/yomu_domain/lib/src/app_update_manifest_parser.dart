import 'package:yomu_domain/src/app_update.dart';

/// `update-manifest.json` 与 GitHub Releases JSON 的纯解析器。
abstract final class UpdateManifestParser {
  static final RegExp _sha256HexPattern = RegExp(r'^[0-9a-fA-F]{64}$');
  static final RegExp _apkAbiPattern = RegExp(
    r'-android-(arm64-v8a|armeabi-v7a|x86_64|universal)\.apk$',
    caseSensitive: false,
  );

  /// 解析 Release 附带的静态 `update-manifest.json`。
  static AppReleaseInfo? parseManifestJson(Map<String, Object?> json) {
    final rawVersion = _nonEmptyString(json['version']);
    final rawTag = _nonEmptyString(json['tag']);
    final versionText = rawVersion ?? _stripLeadingV(rawTag);
    if (versionText == null) return null;
    final parsed = SemanticVersion.tryParse(versionText);
    if (parsed == null) return null;

    final tag = rawTag ?? 'v${parsed.canonical}';
    final releaseUrl = _nonEmptyString(json['releaseUrl']) ?? '';
    final notes = (json['notes'] is String ? json['notes']! as String : '')
        .trim();
    final rawPrerelease = json['prerelease'];
    final isPrerelease = rawPrerelease is bool
        ? rawPrerelease
        : parsed.isPrerelease;

    final rawPublished = _nonEmptyString(json['publishedAt']);
    final publishedAt = rawPublished == null
        ? null
        : DateTime.tryParse(rawPublished);

    final assets = <String, UpdateApkAsset>{};
    final rawAndroid = json['android'];
    if (rawAndroid is Map) {
      for (final entry in rawAndroid.entries) {
        final abi = entry.key;
        final value = entry.value;
        if (abi is! String || abi.isEmpty || value is! Map) continue;
        final url = _nonEmptyString(value['url']);
        final sha256 = _validSha256(value['sha256']);
        if (url == null || sha256 == null) continue;
        final rawSize = value['size'];
        final sizeBytes = rawSize is int && rawSize > 0 ? rawSize : null;
        assets[abi] = UpdateApkAsset(
          abi: abi,
          url: url,
          sha256: sha256,
          sizeBytes: sizeBytes,
        );
      }
    }

    return AppReleaseInfo(
      version: parsed.canonical,
      tag: tag,
      isPrerelease: isPrerelease,
      notes: notes,
      releaseUrl: releaseUrl,
      androidAssets: Map<String, UpdateApkAsset>.unmodifiable(assets),
      publishedAt: publishedAt,
    );
  }

  /// 解析 `SHA256SUMS.txt` 内容为 `文件名 -> 小写 sha256`。
  static Map<String, String> parseSha256Sums(String content) {
    final result = <String, String>{};
    for (final rawLine in content.split('\n')) {
      final line = rawLine.trim();
      if (line.isEmpty) continue;
      final parts = line.split(RegExp(r'\s+'));
      if (parts.length < 2) continue;
      final hash = _validSha256(parts.first);
      if (hash == null) continue;
      var fileName = parts[1].trim();
      if (fileName.startsWith('*')) fileName = fileName.substring(1);
      if (fileName.isNotEmpty) result[fileName] = hash;
    }
    return result;
  }

  /// 从 GitHub Releases API 单条 JSON 回退构建 [AppReleaseInfo]（兼容不含 manifest 的旧版本）。
  static AppReleaseInfo? parseGitHubReleaseJson(
    Map<String, Object?> json, {
    Map<String, String> sha256ByFileName = const <String, String>{},
  }) {
    if (json['draft'] == true) return null;
    final tag = _nonEmptyString(json['tag_name']);
    final versionText = _stripLeadingV(tag);
    if (tag == null || versionText == null) return null;
    final parsed = SemanticVersion.tryParse(versionText);
    if (parsed == null) return null;

    final isPrerelease =
        (json['prerelease'] is bool && json['prerelease']! as bool) ||
        parsed.isPrerelease;
    final notes = (json['body'] is String ? json['body']! as String : '')
        .trim();
    final releaseUrl = _nonEmptyString(json['html_url']) ?? '';
    final rawPublished = _nonEmptyString(json['published_at']);
    final publishedAt = rawPublished == null
        ? null
        : DateTime.tryParse(rawPublished);

    final assets = <String, UpdateApkAsset>{};
    final rawAssets = json['assets'];
    if (rawAssets is List) {
      for (final item in rawAssets) {
        if (item is! Map) continue;
        final name = _nonEmptyString(item['name']);
        final url = _nonEmptyString(item['browser_download_url']);
        if (name == null || url == null) continue;
        final abiMatch = _apkAbiPattern.firstMatch(name);
        if (abiMatch == null) continue;
        final abi = abiMatch.group(1)!.toLowerCase();
        final sha256 = _validSha256(sha256ByFileName[name]);
        if (sha256 == null) continue;
        final rawSize = item['size'];
        final sizeBytes = rawSize is int && rawSize > 0 ? rawSize : null;
        assets[abi] = UpdateApkAsset(
          abi: abi,
          url: url,
          sha256: sha256,
          sizeBytes: sizeBytes,
        );
      }
    }

    return AppReleaseInfo(
      version: parsed.canonical,
      tag: tag,
      isPrerelease: isPrerelease,
      notes: notes,
      releaseUrl: releaseUrl,
      androidAssets: Map<String, UpdateApkAsset>.unmodifiable(assets),
      publishedAt: publishedAt,
    );
  }

  static String? _nonEmptyString(Object? raw) {
    if (raw is! String) return null;
    final trimmed = raw.trim();
    return trimmed.isEmpty ? null : trimmed;
  }

  static String? _stripLeadingV(String? raw) {
    if (raw == null) return null;
    final trimmed = raw.trim();
    if (trimmed.isEmpty) return null;
    return (trimmed.startsWith('v') || trimmed.startsWith('V'))
        ? trimmed.substring(1)
        : trimmed;
  }

  static String? _validSha256(Object? raw) {
    final text = _nonEmptyString(raw);
    if (text == null || !_sha256HexPattern.hasMatch(text)) return null;
    return text.toLowerCase();
  }
}
