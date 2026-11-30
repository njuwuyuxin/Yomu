import 'dart:io';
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
