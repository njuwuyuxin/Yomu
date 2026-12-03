import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:yomu/src/data/remote_mount/remote_mount_config.dart';
import 'package:yomu_platform/yomu_platform.dart';

bool isWebDavRedirect(int code) =>
    code == 301 || code == 302 || code == 303 || code == 307 || code == 308;

String webDavOriginOf(Uri uri) =>
    '${uri.scheme.toLowerCase()}://${uri.host.toLowerCase()}:${uri.port}';

ExternalRootErrorKind mapWebDavHttpStatus(int code) => switch (code) {
  401 || 403 => ExternalRootErrorKind.authFailed,
  404 || 410 => ExternalRootErrorKind.notFound,
  _ => ExternalRootErrorKind.ioError,
};

final RegExp _webDavContentRangePattern = RegExp(
  r'^bytes\s+(\d+)-(\d+)/(\d+|\*)$',
  caseSensitive: false,
);

/// 解析 RFC 9110 `Content-Range: bytes <start>-<end>/<total|*>` 响应头。
///
/// 遇到缺失、格式非法、`end < start` 或 `total <= end` 时一律返回 `null`。
({int start, int end, int? total})? parseWebDavContentRange(String header) {
  final match = _webDavContentRangePattern.firstMatch(header.trim());
  if (match == null) return null;
  final start = int.tryParse(match.group(1)!);
  final end = int.tryParse(match.group(2)!);
  final totalRaw = match.group(3)!;
  final total = totalRaw == '*' ? null : int.tryParse(totalRaw);
  if (start == null || end == null || start < 0 || end < start) return null;
  if (totalRaw != '*' && (total == null || total <= end)) return null;
  return (start: start, end: end, total: total);
}

/// 校验 HTTP 206 `Partial Content` 的 `Content-Range` 与响应体字节长度完全匹配请求区间。
Uint8List verifyWebDavPartialContentResponse({
  required HttpHeaders headers,
  required Uint8List body,
  required Uri fileUri,
  required int requestedStart,
  required int requestedEnd,
}) {
  final rawHeader = headers.value(HttpHeaders.contentRangeHeader);
  if (rawHeader == null || rawHeader.trim().isEmpty) {
    throw ExternalRootException(
      ExternalRootErrorKind.ioError,
      'HTTP 206 for ${fileUri.path} missing Content-Range header',
    );
  }
  final parsed = parseWebDavContentRange(rawHeader);
  if (parsed == null) {
    throw ExternalRootException(
      ExternalRootErrorKind.ioError,
      'HTTP 206 for ${fileUri.path} returned invalid Content-Range: $rawHeader',
    );
  }
  if (parsed.start != requestedStart || parsed.end > requestedEnd) {
    throw ExternalRootException(
      ExternalRootErrorKind.ioError,
      'HTTP 206 Content-Range mismatch for ${fileUri.path}: '
      'requested $requestedStart-$requestedEnd, got ${parsed.start}-${parsed.end}',
    );
  }
  if (parsed.total != null) {
    final expectedEnd = math.min(requestedEnd, parsed.total! - 1);
    if (parsed.end != expectedEnd) {
      throw ExternalRootException(
        ExternalRootErrorKind.ioError,
        'HTTP 206 Content-Range truncated for ${fileUri.path}: '
        'expected end $expectedEnd, got ${parsed.end}/${parsed.total}',
      );
    }
  }
  final expectedBytes = parsed.end - parsed.start + 1;
  if (body.length != expectedBytes) {
    throw ExternalRootException(
      ExternalRootErrorKind.ioError,
      'HTTP 206 body length mismatch for ${fileUri.path}: '
      'expected $expectedBytes bytes, got ${body.length}',
    );
  }
  return body;
}

int? parseWebDavContentRangeTotal(String header) {
  final slash = header.lastIndexOf('/');
  if (slash < 0 || slash + 1 >= header.length) return null;
  final tail = header.substring(slash + 1).trim();
  if (tail == '*') return null;
  return int.tryParse(tail);
}

Future<Uint8List> readWebDavResponseBytes(
  HttpClientResponse response, {
  int? maxBytes,
}) async {
  final builder = BytesBuilder(copy: false);
  var total = 0;
  await for (final chunk in response) {
    total += chunk.length;
    if (maxBytes != null && total > maxBytes) {
      throw const ExternalRootException(
        ExternalRootErrorKind.unsupported,
        'Response exceeded expected byte limit',
      );
    }
    builder.add(chunk);
  }
  return builder.takeBytes();
}

Uri resolveWebDavDirectoryUri(String baseUrl, String remotePath) {
  final base = Uri.parse(stripUriUserInfo(baseUrl));
  final baseSegments = base.pathSegments.where((s) => s.isNotEmpty).toList();
  final extraSegments = normalizeRemoteMountPath(remotePath)
      .split('/')
      .where((s) => s.isNotEmpty)
      .toList();
  final combined = <String>[...baseSegments, ...extraSegments];
  final encodedPath = combined.isEmpty
      ? '/'
      : '/${combined.map(Uri.encodeComponent).join('/')}/';
  return base.replace(path: encodedPath);
}

Uri resolveWebDavHrefUri(Uri baseDirUri, String href) {
  final parsed = Uri.tryParse(href);
  if (parsed != null && parsed.hasScheme && parsed.host.isNotEmpty) {
    return parsed;
  }
  return baseDirUri.resolve(href);
}

/// 确保 WebDAV 目录 URI 以 `/` 结尾，使相对 `href` 能按 RFC 3986 正确解析到子目录内。
Uri ensureWebDavDirectoryUri(Uri uri) {
  if (uri.path.isEmpty) return uri.replace(path: '/');
  if (uri.path.endsWith('/')) return uri;
  final segments = _nonEmptyPathSegments(uri);
  return uri.replace(
    pathSegments: segments.isEmpty
        ? const <String>['']
        : <String>[...segments, ''],
  );
}

/// 从已解析的 WebDAV 资源 `href` 中提取相对于 `baseUrl` 路径前缀的规范化挂载路径。
String webDavRemotePathFromHref({
  required String baseUrl,
  required String resourceHref,
}) {
  final base = Uri.parse(stripUriUserInfo(baseUrl));
  final target = Uri.parse(resourceHref);
  final baseSegments = _nonEmptyPathSegments(base);
  final targetSegments = _nonEmptyPathSegments(target);
  final stripLen = _hasSegmentPrefix(targetSegments, baseSegments)
      ? baseSegments.length
      : 0;
  final relSegments = targetSegments.sublist(stripLen);
  if (relSegments.isEmpty) return '/';
  return '/${relSegments.join('/')}';
}

String normalizeWebDavDecodedPath(String rawPath) {
  var decoded = rawPath;
  try {
    decoded = Uri.decodeComponent(rawPath);
  } on ArgumentError {
    decoded = rawPath;
  }
  while (decoded.endsWith('/') && decoded.length > 1) {
    decoded = decoded.substring(0, decoded.length - 1);
  }
  return decoded.isEmpty ? '/' : decoded;
}

String lastWebDavDecodedSegment(String rawPath) {
  final norm = normalizeWebDavDecodedPath(rawPath);
  if (norm == '/') return '';
  return norm.split('/').last;
}

/// 将持久化或此前枚举到的 WebDAV 文件 URI 重写到当前活跃端点（主地址或备用地址）。
///
/// - 重新构造 [Uri] 替换 scheme / host / port：目标端点使用协议默认端口（无显式端口）时
///   绝不保留原 URI 端口（避免 Dart `Uri.replace(port: null)` 沿用旧端口）；
/// - 剥离源端点的 base path 前缀并替换为目标端点的 base path 前缀（支持主↔备双向切换）。
Uri rewriteWebDavUriToEndpoint({
  required String rawFileUri,
  required String activeBaseUrl,
  required WebDavMountConfig config,
  required bool activeIsFallback,
}) {
  final file = Uri.parse(rawFileUri);
  final active = Uri.parse(stripUriUserInfo(activeBaseUrl));
  final primary = Uri.parse(stripUriUserInfo(config.primaryUrl));
  final fallbackRaw = config.fallbackUrl?.trim();
  final fallback = (fallbackRaw != null && fallbackRaw.isNotEmpty)
      ? Uri.parse(stripUriUserInfo(fallbackRaw))
      : null;
  final other = activeIsFallback ? primary : fallback;

  final fileSegments = _nonEmptyPathSegments(file);
  final activeBase = _nonEmptyPathSegments(active);
  final otherBase = other == null ? null : _nonEmptyPathSegments(other);
  final combined = _rewriteWebDavPathSegments(
    file: file,
    fileSegments: fileSegments,
    active: active,
    activeBase: activeBase,
    other: other,
    otherBase: otherBase,
  );
  final trailingSlash = file.path.endsWith('/') && combined.isNotEmpty;
  final outSegments = combined.isEmpty
      ? const <String>['']
      : trailingSlash
      ? <String>[...combined, '']
      : combined;

  return Uri(
    scheme: active.scheme,
    host: active.host,
    port: active.hasPort ? active.port : null,
    pathSegments: outSegments,
    query: file.hasQuery ? file.query : null,
    fragment: file.hasFragment ? file.fragment : null,
  );
}

List<String> _rewriteWebDavPathSegments({
  required Uri file,
  required List<String> fileSegments,
  required Uri active,
  required List<String> activeBase,
  required Uri? other,
  required List<String>? otherBase,
}) {
  final matchesActive = _sameWebDavOrigin(file, active);
  final matchesOther = other != null && _sameWebDavOrigin(file, other);

  if (matchesOther && !matchesActive) {
    final stripLen = _hasSegmentPrefix(fileSegments, otherBase!)
        ? otherBase.length
        : 0;
    return <String>[...activeBase, ...fileSegments.sublist(stripLen)];
  }
  if (matchesActive && !matchesOther) {
    return fileSegments;
  }

  // 同源不同路径前缀，或已编辑过主/备地址：按最长匹配前缀剥离原 base path。
  final activeMatches = _hasSegmentPrefix(fileSegments, activeBase);
  final otherMatches =
      otherBase != null && _hasSegmentPrefix(fileSegments, otherBase);
  var stripLen = 0;
  if (activeMatches && otherMatches) {
    stripLen = otherBase.length > activeBase.length
        ? otherBase.length
        : activeBase.length;
  } else if (otherMatches) {
    stripLen = otherBase.length;
  } else if (activeMatches) {
    stripLen = activeBase.length;
  }
  return <String>[...activeBase, ...fileSegments.sublist(stripLen)];
}

List<String> _nonEmptyPathSegments(Uri uri) =>
    uri.pathSegments.where((s) => s.isNotEmpty).toList(growable: false);

bool _hasSegmentPrefix(List<String> full, List<String> prefix) {
  if (prefix.length > full.length) return false;
  for (var i = 0; i < prefix.length; i++) {
    if (full[i] != prefix[i]) return false;
  }
  return true;
}

bool _sameWebDavOrigin(Uri a, Uri b) =>
    a.scheme.toLowerCase() == b.scheme.toLowerCase() &&
    a.host.toLowerCase() == b.host.toLowerCase() &&
    a.port == b.port;
