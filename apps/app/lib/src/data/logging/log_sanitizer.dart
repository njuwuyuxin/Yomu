/// 日志导出与落盘前的隐私脱敏管道。
///
/// 目标：在保留错误类型、状态码、路径尾部与堆栈可读性的前提下，
/// 抹除自建服务器地址、内网 IP、认证凭据、邮箱与本机用户名目录。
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

  /// 对单段文本执行全套脱敏规则。
  ///
  /// [extraSecrets] 可传入运行时已知敏感串（例如当前已保存服务器的 baseUrl/host），
  /// 会在通用正则前优先精准替换，防止无协议前缀的裸域名漏网。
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

    // 3. URL 中的凭据与非公开域名。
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

    // 6. 桌面端/Android 路径里的用户名段。
    out = out.replaceAllMapped(
      _unixUserPathPattern,
      (Match m) => '${m.group(1)}<redacted-user>',
    );
    out = out.replaceAllMapped(
      _windowsUserPathPattern,
      (Match m) => '${m.group(1)}<redacted-user>',
    );

    return out;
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
