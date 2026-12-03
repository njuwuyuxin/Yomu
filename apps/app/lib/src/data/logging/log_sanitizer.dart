import 'dart:convert';
import 'dart:io';

import 'package:yomu_local_archive/yomu_local_archive.dart';
import 'package:yomu_platform/yomu_platform.dart';

/// 日志导出与落盘前的隐私脱敏管道。
///
/// 目标：在保留错误类型、状态码、扩展名指纹与堆栈可读性的前提下，
/// 从源头与落盘双层阻断自建服务器地址、内网 IP、认证凭据、邮箱、
/// 挂载根名称以及本机/网盘漫画路径外泄。
abstract final class LogSanitizer {
  /// 允许保留的公开更新源域名，方便排查 GitHub 自更新问题。
  static const Set<String> _publicAllowedHosts = <String>{
    'github.com',
    'api.github.com',
    'objects.githubusercontent.com',
    'release-assets.githubusercontent.com',
  };

  /// 带认证头 / 敏感键值的常见表达（HTTP header、query param、JSON 键等）。
  static final RegExp _authHeaderPattern = RegExp(
    r'\b(authorization|x-api-key|proxy-authorization|cookie|set-cookie)\s*[:=]\s*([^\r\n,;]+)',
    caseSensitive: false,
  );

  static final RegExp _bearerOrBasicPattern = RegExp(
    r'\b(Bearer|Basic)\s+[A-Za-z0-9._~+/=-]{6,}',
    caseSensitive: false,
  );

  static final RegExp _secretKeyValuePattern = RegExp(
    r'''(["']?(?:password|passwd|pwd|token|access_token|refresh_token|api_key|apikey|secret|passphrase|session_id|jsessionid)["']?\s*[:=]\s*)(["']?)([^"'\s,&;}\]]+)\2''',
    caseSensitive: false,
  );

  /// URL 匹配（http / https / webdav / webdavs / smb）。
  static final RegExp _urlPattern = RegExp(
    r'\b((?:https?|webdavs?|smb)://)([^\s/\\"\x27<>]+)',
    caseSensitive: false,
  );

  /// Android SAF `content://` 文档树与单文件 URI（常包含卷标与用户目录/书名）。
  static final RegExp _contentUriPattern = RegExp(
    r'\bcontent://[^\s"\x27<>]+',
    caseSensitive: false,
  );

  /// 邮箱地址。
  static final RegExp _emailPattern = RegExp(
    r'\b[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\.[A-Za-z]{2,}\b',
  );

  /// IPv4 地址（含可选端口）。
  static final RegExp _ipv4Pattern = RegExp(
    r'\b(?:(?:25[0-5]|2[0-4]\d|1?\d?\d)\.){3}(?:25[0-5]|2[0-4]\d|1?\d?\d)(?::\d{1,5})?\b',
  );

  /// macOS / Linux / Windows 主目录下的用户名段。
  static final RegExp _unixUserPathPattern = RegExp(
    r'(/Users/|/home/)([^/\s"\x27]+)',
  );

  static final RegExp _windowsUserPathPattern = RegExp(
    r'([A-Za-z]:\\Users\\)([^\\\s"\x27]+)',
  );

  /// Android 外部存储目录（含外挂目录名与漫画文件名）。
  static final RegExp _androidExternalStoragePattern = RegExp(
    r'/storage/emulated/\d+/[^\s"\x27<>]+',
  );

  /// Android 应用私有数据目录（`/data/data/<pkg>/...`、`/data/user/<id>/<pkg>/...`、`/data/user_de/<id>/<pkg>/...`）。
  static final RegExp _androidAppDataPattern = RegExp(
    r'(/data/(?:data|user/\d+|user_de/\d+)/)[^\s"\x27<>)]+',
  );

  /// iOS 应用沙盒/容器路径。
  static final RegExp _iosContainerPathPattern = RegExp(
    r'/var/mobile/Containers/[^\s"\x27<>]+',
  );

  static final RegExp _safeExtensionPattern = RegExp(r'^[a-zA-Z0-9]{1,8}$');

  /// 源头脱敏文件或目录路径：剥离目录层级与漫画文件名，仅保留扩展名与稳定 8 位指纹。
  ///
  /// 同一坏文件反复报错时会产生一致指纹，便于排查关联，但不暴露任何书名或目录结构。
  static String redactPath(String? path) {
    final trimmed = path?.trim() ?? '';
    if (trimmed.isEmpty) return '<empty-path>';
    final hash = _shortFingerprint(trimmed);
    final normalized = trimmed.replaceAll(r'\', '/');
    final lastSegment = normalized.split('/').last;
    final dot = lastSegment.lastIndexOf('.');
    if (dot > 0 && dot < lastSegment.length - 1) {
      final ext = lastSegment.substring(dot + 1).toLowerCase();
      if (_safeExtensionPattern.hasMatch(ext)) {
        return '<path:.$ext#$hash>';
      }
    }
    return '<path#$hash>';
  }

  /// 源头脱敏用户自由命名标签（如外部挂载根显示名、书库名、服务器别名）。
  static String redactLabel(String? label) {
    final trimmed = label?.trim() ?? '';
    if (trimmed.isEmpty) return '<empty-label>';
    return '<label#${_shortFingerprint(trimmed)}>';
  }

  /// 对异常对象执行类型感知的结构化脱敏摘要（供 [AppLogger] 在入库前统一调用）。
  ///
  /// 优先剥离 `FileSystemException.path`、`SocketException.address` 等结构化敏感字段，
  /// 再对剩余描述文本执行 [sanitize]。
  static String describeError(
    Object error, {
    Iterable<String> extraSecrets = const <String>[],
  }) {
    if (error is FileSystemException) {
      final msg = sanitize(error.message, extraSecrets: extraSecrets);
      final osCode = error.osError?.errorCode;
      final pathPart = error.path == null || error.path!.isEmpty
          ? ''
          : ', path=${redactPath(error.path)}';
      final osPart = osCode == null ? '' : ', osError=$osCode';
      return 'FileSystemException($msg$osPart$pathPart)';
    }
    if (error is SocketException) {
      final msg = sanitize(error.message, extraSecrets: extraSecrets);
      final osCode = error.osError?.errorCode;
      final osPart = osCode == null ? '' : ', osError=$osCode';
      return 'SocketException($msg$osPart)';
    }
    if (error is ExternalRootException) {
      final msg = sanitize(error.message, extraSecrets: extraSecrets);
      return 'ExternalRootException(kind=${error.kind.name}, message=$msg)';
    }
    if (error is ArchiveException) {
      final detail = error.detail;
      final detailPart = detail == null || detail.isEmpty
          ? ''
          : ', detail=${sanitize(detail, extraSecrets: extraSecrets)}';
      return 'ArchiveException(kind=${error.kind.name}$detailPart)';
    }
    if (error is String) {
      return sanitize(error, extraSecrets: extraSecrets);
    }
    final raw = error.toString();
    final typeName = error.runtimeType.toString();
    final sanitized = sanitize(raw, extraSecrets: extraSecrets);
    if (sanitized.startsWith(typeName)) {
      return sanitized;
    }
    return '$typeName: $sanitized';
  }

  /// 对单段文本执行全套脱敏规则。
  ///
  /// [extraSecrets] 可传入运行时已知敏感串（例如当前已保存服务器的 baseUrl/host、
  /// 挂载根名称与主机），会在通用正则前优先精准替换，防止无协议前缀的裸域名或标签漏网。
  static String sanitize(
    String input, {
    Iterable<String> extraSecrets = const <String>[],
  }) {
    if (input.isEmpty) return input;
    var out = input;

    // 1. 优先替换调用方显式提供的已知敏感值（按长度降序，避免短串破坏长串）。
    final extras =
        extraSecrets
            .map((String s) => s.trim())
            .where((String s) => s.length >= 3)
            .toSet()
            .toList()
          ..sort((String a, String b) => b.length.compareTo(a.length));
    for (final secret in extras) {
      if (_isPublicAllowedHost(secret)) continue;
      out = out.replaceAll(secret, '<redacted-host>');
    }

    // 2. 认证头与 Token / 密码键值对。
    out = out.replaceAllMapped(_authHeaderPattern, (Match m) {
      return '${m.group(1)}: <redacted>';
    });
    out = out.replaceAllMapped(_bearerOrBasicPattern, (Match m) {
      return '${m.group(1)} <redacted>';
    });
    out = out.replaceAllMapped(_secretKeyValuePattern, (Match m) {
      final prefix = m.group(1) ?? '';
      final quote = m.group(2) ?? '';
      return '$prefix$quote<redacted>$quote';
    });

    // 3. URL 中的凭据与非公开域名，以及 Android SAF content:// URI。
    out = out.replaceAllMapped(_urlPattern, (Match m) {
      final scheme = m.group(1) ?? '';
      final authority = m.group(2) ?? '';
      final atIndex = authority.lastIndexOf('@');
      final hostPort = atIndex >= 0
          ? authority.substring(atIndex + 1)
          : authority;
      final hostOnly = _extractHost(hostPort);
      if (atIndex < 0 && _isPublicAllowedHost(hostOnly)) {
        return '$scheme$authority';
      }
      final prefix = atIndex >= 0 ? '<redacted-cred>@' : '';
      return '$scheme$prefix<redacted-host>';
    });
    out = out.replaceAll(_contentUriPattern, 'content://<redacted-uri>');

    // 4. 邮箱。
    out = out.replaceAll(_emailPattern, '<redacted-email>');

    // 5. IPv4（本地回环 127.0.0.1 保留便于识别 Wi-Fi 传书/本机回环语义，其余一律脱敏）。
    out = out.replaceAllMapped(_ipv4Pattern, (Match m) {
      final matched = m.group(0) ?? '';
      if (matched == '127.0.0.1' || matched.startsWith('127.0.0.1:')) {
        return matched;
      }
      return '<redacted-ip>';
    });

    // 6. 桌面端与移动端路径里的敏感用户段。
    out = out.replaceAllMapped(
      _unixUserPathPattern,
      (Match m) => '${m.group(1)}<redacted-user>',
    );
    out = out.replaceAllMapped(
      _windowsUserPathPattern,
      (Match m) => '${m.group(1)}<redacted-user>',
    );
    out = out.replaceAll(
      _androidExternalStoragePattern,
      '/storage/emulated/<redacted-path>',
    );
    out = out.replaceAllMapped(
      _androidAppDataPattern,
      (Match m) => '${m.group(1)}<redacted-path>',
    );
    out = out.replaceAll(
      _iosContainerPathPattern,
      '/var/mobile/Containers/<redacted-path>',
    );

    return out;
  }

  /// 32 位 FNV-1a 稳定短指纹（8 位小写十六进制），仅用于日志关联去敏。
  static String _shortFingerprint(String input) {
    var hash = 0x811c9dc5;
    for (final byte in utf8.encode(input)) {
      hash ^= byte;
      hash = (hash * 0x01000193) & 0xffffffff;
    }
    return hash.toRadixString(16).padLeft(8, '0');
  }

  static String _extractHost(String hostPort) {
    if (hostPort.startsWith('[')) {
      final end = hostPort.indexOf(']');
      if (end > 0) return hostPort.substring(1, end).toLowerCase();
    }
    final colon = hostPort.lastIndexOf(':');
    if (colon > 0) return hostPort.substring(0, colon).toLowerCase();
    return hostPort.toLowerCase();
  }

  static bool _isPublicAllowedHost(String host) =>
      _publicAllowedHosts.contains(host.toLowerCase());
}
