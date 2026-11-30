import 'dart:convert';

/// 挂载网盘的敏感认证凭据（仅存于系统钥匙串 / Keystore，绝不写入 SQLite）。
final class MountCredentials {
  const MountCredentials({this.username = '', this.password = ''});

  final String username;
  final String password;

  bool get isAnonymous => username.isEmpty && password.isEmpty;

  Map<String, Object?> toJson() => <String, Object?>{
    'username': username,
    'password': password,
  };

  static MountCredentials fromJson(Map<String, Object?> json) =>
      MountCredentials(
        username: (json['username'] as String?) ?? '',
        password: (json['password'] as String?) ?? '',
      );

  @override
  bool operator ==(Object other) =>
      other is MountCredentials &&
      other.username == username &&
      other.password == password;

  @override
  int get hashCode => Object.hash(username, password);
}

/// WebDAV 挂载根目录的非敏感配置（持久化于 `LocalMountedRootsRows.configJson`）。
final class WebDavMountConfig {
  const WebDavMountConfig({
    required this.primaryUrl,
    this.fallbackUrl,
    this.remotePath = '/',
    this.certificateFingerprint,
    this.fallbackCertificateFingerprint,
    this.rangeSupported = true,
  });

  /// 主服务基础地址（如 `http://192.168.1.10:5005`），不含用户名/密码。
  final String primaryUrl;

  /// 可选备用地址（如外网 DDNS `https://nas.example.com:5006`）。
  final String? fallbackUrl;

  /// 挂载的远程子目录路径（以 `/` 开头，如 `/Comics/Manga`）。
  final String remotePath;

  /// 主地址自签名证书 TOFU SHA-256 指纹（小写 64 hex）。
  final String? certificateFingerprint;

  /// 备用地址自签名证书 TOFU SHA-256 指纹（小写 64 hex）。
  final String? fallbackCertificateFingerprint;

  /// 服务端是否支持 HTTP `206 Partial Content` 随机读取。
  final bool rangeSupported;

  String toJsonString() => jsonEncode(<String, Object?>{
    'primaryUrl': stripUriUserInfo(primaryUrl),
    if (fallbackUrl != null && fallbackUrl!.trim().isNotEmpty)
      'fallbackUrl': stripUriUserInfo(fallbackUrl!),
    'remotePath': normalizeRemoteMountPath(remotePath),
    if (certificateFingerprint != null && certificateFingerprint!.isNotEmpty)
      'certificateFingerprint': certificateFingerprint,
    if (fallbackCertificateFingerprint != null &&
        fallbackCertificateFingerprint!.isNotEmpty)
      'fallbackCertificateFingerprint': fallbackCertificateFingerprint,
    'rangeSupported': rangeSupported,
  });

  static WebDavMountConfig? tryParse(String? raw, {String fallbackUri = ''}) {
    if (raw != null && raw.trim().isNotEmpty) {
      try {
        final decoded = jsonDecode(raw);
        if (decoded is Map<String, Object?>) {
          final primary = (decoded['primaryUrl'] as String?)?.trim() ?? '';
          if (primary.isNotEmpty) {
            final fallback = (decoded['fallbackUrl'] as String?)?.trim();
            return WebDavMountConfig(
              primaryUrl: stripUriUserInfo(primary),
              fallbackUrl: (fallback == null || fallback.isEmpty)
                  ? null
                  : stripUriUserInfo(fallback),
              remotePath: normalizeRemoteMountPath(
                (decoded['remotePath'] as String?) ?? '/',
              ),
              certificateFingerprint:
                  decoded['certificateFingerprint'] as String?,
              fallbackCertificateFingerprint:
                  decoded['fallbackCertificateFingerprint'] as String?,
              rangeSupported: decoded['rangeSupported'] != false,
            );
          }
        }
      } on FormatException {
        // 损坏 JSON 温和回退至 fallbackUri 解析。
      }
    }
    if (fallbackUri.trim().isEmpty) return null;
    final clean = stripUriUserInfo(fallbackUri);
    final uri = Uri.tryParse(clean);
    if (uri == null || !uri.hasScheme || uri.host.isEmpty) return null;
    final origin = Uri(
      scheme: uri.scheme,
      host: uri.host,
      port: uri.hasPort ? uri.port : null,
    ).toString();
    return WebDavMountConfig(
      primaryUrl: origin,
      remotePath: normalizeRemoteMountPath(uri.path),
    );
  }

  /// 生成持久化在 `uriOrBookmark` 中的无密规范化显示地址。
  String toCanonicalUri() => joinRemoteBaseAndPath(primaryUrl, remotePath);

  WebDavMountConfig copyWith({
    String? primaryUrl,
    String? fallbackUrl,
    bool clearFallbackUrl = false,
    String? remotePath,
    String? certificateFingerprint,
    String? fallbackCertificateFingerprint,
    bool? rangeSupported,
  }) => WebDavMountConfig(
    primaryUrl: primaryUrl ?? this.primaryUrl,
    fallbackUrl: clearFallbackUrl ? null : (fallbackUrl ?? this.fallbackUrl),
    remotePath: remotePath ?? this.remotePath,
    certificateFingerprint:
        certificateFingerprint ?? this.certificateFingerprint,
    fallbackCertificateFingerprint:
        fallbackCertificateFingerprint ?? this.fallbackCertificateFingerprint,
    rangeSupported: rangeSupported ?? this.rangeSupported,
  );
}

/// SMB (v2/v3) 挂载根目录的非敏感配置（持久化于 `LocalMountedRootsRows.configJson`）。
final class SmbMountConfig {
  const SmbMountConfig({
    required this.host,
    required this.shareName,
    this.port = 445,
    this.fallbackHost,
    this.fallbackPort = 445,
    this.domain = '',
    this.remotePath = '/',
  });

  final String host;
  final int port;
  final String? fallbackHost;
  final int fallbackPort;
  final String shareName;
  final String domain;
  final String remotePath;

  String toJsonString() => jsonEncode(<String, Object?>{
    'host': host.trim(),
    'port': port,
    if (fallbackHost != null && fallbackHost!.trim().isNotEmpty)
      'fallbackHost': fallbackHost!.trim(),
    if (fallbackHost != null && fallbackHost!.trim().isNotEmpty)
      'fallbackPort': fallbackPort,
    'shareName': shareName.trim(),
    if (domain.trim().isNotEmpty) 'domain': domain.trim(),
    'remotePath': normalizeRemoteMountPath(remotePath),
  });

  static SmbMountConfig? tryParse(String? raw, {String fallbackUri = ''}) {
    if (raw != null && raw.trim().isNotEmpty) {
      try {
        final decoded = jsonDecode(raw);
        if (decoded is Map<String, Object?>) {
          final host = (decoded['host'] as String?)?.trim() ?? '';
          final share = (decoded['shareName'] as String?)?.trim() ?? '';
          if (host.isNotEmpty && share.isNotEmpty) {
            final fb = (decoded['fallbackHost'] as String?)?.trim();
            return SmbMountConfig(
              host: host,
              port: (decoded['port'] as int?) ?? 445,
              fallbackHost: (fb == null || fb.isEmpty) ? null : fb,
              fallbackPort: (decoded['fallbackPort'] as int?) ?? 445,
              shareName: share,
              domain: (decoded['domain'] as String?)?.trim() ?? '',
              remotePath: normalizeRemoteMountPath(
                (decoded['remotePath'] as String?) ?? '/',
              ),
            );
          }
        }
      } on FormatException {
        // 损坏 JSON 温和回退至 fallbackUri。
      }
    }
    final uri = Uri.tryParse(fallbackUri.trim());
    if (uri == null || uri.scheme.toLowerCase() != 'smb' || uri.host.isEmpty) {
      return null;
    }
    final segments = uri.pathSegments.where((s) => s.isNotEmpty).toList();
    if (segments.isEmpty) return null;
    final sub = segments.length > 1 ? '/${segments.sublist(1).join('/')}' : '/';
    return SmbMountConfig(
      host: uri.host,
      port: uri.hasPort ? uri.port : 445,
      shareName: segments.first,
      remotePath: normalizeRemoteMountPath(sub),
    );
  }

  /// 生成无密 `smb://host[:port]/share[/subpath]` 规范地址。
  String toCanonicalUri() {
    final portSuffix = port == 445 ? '' : ':$port';
    final normSub = normalizeRemoteMountPath(remotePath);
    final subPart = normSub == '/' ? '' : normSub;
    return 'smb://${host.trim()}$portSuffix/${shareName.trim()}$subPart';
  }
}

/// 剥离 URI 中意外携带的 `user:pass@`，保证持久化 URL 零凭据泄漏。
String stripUriUserInfo(String raw) {
  final trimmed = raw.trim();
  final uri = Uri.tryParse(trimmed);
  if (uri == null || uri.userInfo.isEmpty) return trimmed;
  return uri.replace(userInfo: '').toString();
}

/// 规范化远程挂载子路径：统一 `/` 分隔、去除 `..`、始终以 `/` 开头且非根不带尾斜杠。
String normalizeRemoteMountPath(String raw) {
  final norm = raw.replaceAll(r'\', '/').trim();
  final parts = <String>[];
  for (final seg in norm.split('/')) {
    final s = seg.trim();
    if (s.isEmpty || s == '.' || s == '..') continue;
    parts.add(s);
  }
  return parts.isEmpty ? '/' : '/${parts.join('/')}';
}

/// 拼接基础服务地址与远程子路径，避免双斜杠或丢路径前缀。
String joinRemoteBaseAndPath(String baseUrl, String remotePath) {
  var base = stripUriUserInfo(baseUrl);
  while (base.endsWith('/')) {
    base = base.substring(0, base.length - 1);
  }
  final norm = normalizeRemoteMountPath(remotePath);
  return norm == '/' ? base : '$base$norm';
}
