import 'dart:convert';

import 'package:crypto/crypto.dart';

/// 构造 HTTP Basic 认证头值。
String buildBasicAuthHeader(String username, String password) {
  final token = base64Encode(utf8.encode('$username:$password'));
  return 'Basic $token';
}

/// 解析后的 HTTP Digest `WWW-Authenticate` 质询参数（RFC 2617 / RFC 7616）。
final class DigestChallenge {
  const DigestChallenge({
    required this.realm,
    required this.nonce,
    this.qop,
    this.opaque,
    this.algorithm = 'MD5',
  });

  final String realm;
  final String nonce;
  final String? qop;
  final String? opaque;
  final String algorithm;

  /// 从 `WWW-Authenticate` 响应头列表提取首个 Digest 质询；无则返回 `null`。
  static DigestChallenge? tryParse(List<String>? headers) {
    if (headers == null) return null;
    for (final raw in headers) {
      final trimmed = raw.trim();
      final idx = trimmed.toLowerCase().indexOf('digest ');
      if (idx < 0) continue;
      final paramsStr = trimmed.substring(idx + 7);
      final params = _parseAuthParams(paramsStr);
      final realm = params['realm'];
      final nonce = params['nonce'];
      if (realm == null || nonce == null) continue;
      return DigestChallenge(
        realm: realm,
        nonce: nonce,
        qop: params['qop'],
        opaque: params['opaque'],
        algorithm: (params['algorithm'] ?? 'MD5').toUpperCase(),
      );
    }
    return null;
  }

  /// 生成针对单次 HTTP 请求的 `Authorization: Digest ...` 响应头。
  String buildAuthorizationHeader({
    required String method,
    required String uriPathAndQuery,
    required String username,
    required String password,
    required int nonceCount,
    String? cnonceOverride,
  }) {
    final hash = _selectHash(algorithm);
    final ha1 = _hexHash(hash, '$username:$realm:$password');
    final ha2 = _hexHash(hash, '$method:$uriPathAndQuery');

    final selectedQop = _selectQop(qop);
    final nc = nonceCount.toRadixString(16).padLeft(8, '0');
    final cnonce =
        cnonceOverride ??
        _hexHash(
          hash,
          '${DateTime.now().microsecondsSinceEpoch}:$nonce:$nc',
        ).substring(0, 16);

    final response = selectedQop != null
        ? _hexHash(hash, '$ha1:$nonce:$nc:$cnonce:$selectedQop:$ha2')
        : _hexHash(hash, '$ha1:$nonce:$ha2');

    final parts = <String>[
      'username="${_escapeQuoted(username)}"',
      'realm="${_escapeQuoted(realm)}"',
      'nonce="${_escapeQuoted(nonce)}"',
      'uri="${_escapeQuoted(uriPathAndQuery)}"',
      'response="$response"',
      'algorithm=$algorithm',
      if (opaque != null) 'opaque="${_escapeQuoted(opaque!)}"',
      if (selectedQop != null) 'qop=$selectedQop',
      if (selectedQop != null) 'nc=$nc',
      if (selectedQop != null) 'cnonce="$cnonce"',
    ];
    return 'Digest ${parts.join(', ')}';
  }
}

Hash _selectHash(String algorithm) {
  final upper = algorithm.toUpperCase();
  if (upper.startsWith('SHA-256') || upper.startsWith('SHA256')) {
    return sha256;
  }
  return md5;
}

String _hexHash(Hash hash, String input) =>
    hash.convert(utf8.encode(input)).toString();

String? _selectQop(String? rawQop) {
  if (rawQop == null || rawQop.trim().isEmpty) return null;
  final options = rawQop
      .split(',')
      .map((s) => s.trim().toLowerCase())
      .where((s) => s.isNotEmpty)
      .toList();
  if (options.contains('auth')) return 'auth';
  return options.isEmpty ? null : options.first;
}

Map<String, String> _parseAuthParams(String input) {
  final out = <String, String>{};
  final re = RegExp(
    r'([A-Za-z0-9_-]+)\s*=\s*(?:"((?:[^"\\]|\\.)*)"|([^,\s]+))',
  );
  for (final m in re.allMatches(input)) {
    final key = m.group(1)!.toLowerCase();
    final quoted = m.group(2);
    final bare = m.group(3);
    out[key] = (quoted != null ? quoted.replaceAll(r'\"', '"') : bare) ?? '';
  }
  return out;
}

String _escapeQuoted(String s) =>
    s.replaceAll(r'\', r'\\').replaceAll('"', r'\"');
