import 'dart:io' show HttpDate;

/// WebDAV `PROPFIND` 解析出的单个远程资源条目。
final class WebDavResource {
  const WebDavResource({
    required this.href,
    required this.displayName,
    required this.isDirectory,
    this.sizeBytes = 0,
    this.lastModifiedMs = 0,
    this.etag,
  });

  final String href;
  final String displayName;
  final bool isDirectory;
  final int sizeBytes;
  final int lastModifiedMs;
  final String? etag;
}

final RegExp _responseTagRe = RegExp(
  r'<(?:[A-Za-z0-9_-]+:)?response\b[^>]*>([\s\S]*?)</(?:[A-Za-z0-9_-]+:)?response>',
  caseSensitive: false,
);
final RegExp _propstatTagRe = RegExp(
  r'<(?:[A-Za-z0-9_-]+:)?propstat\b[^>]*>([\s\S]*?)</(?:[A-Za-z0-9_-]+:)?propstat>',
  caseSensitive: false,
);
final RegExp _collectionTagRe = RegExp(
  r'<(?:[A-Za-z0-9_-]+:)?collection\b[^>]*/?>',
  caseSensitive: false,
);
final RegExp _statusOkRe = RegExp(r'\b200\b');

/// 零外部依赖解析 RFC 4918 WebDAV `multistatus` XML 响应。
///
/// 兼容 `D:` / `d:` / `DAV:` / 无前缀等所有常见命名空间写法（Nextcloud / 群晖 / Alist / Nginx / 坚果云）。
List<WebDavResource> parseWebDavMultistatus(String xml) {
  if (xml.trim().isEmpty) return const <WebDavResource>[];
  final results = <WebDavResource>[];

  for (final match in _responseTagRe.allMatches(xml)) {
    final block = match.group(1) ?? '';
    final rawHref = _extractTagText(block, 'href');
    if (rawHref == null || rawHref.isEmpty) continue;
    final href = _decodeXmlEntities(rawHref).trim();
    if (href.isEmpty) continue;

    final propBlock = _selectOkPropBlock(block);
    final resourceType = _extractTagInner(propBlock, 'resourcetype') ?? '';
    final isDir = _collectionTagRe.hasMatch(resourceType) || href.endsWith('/');

    final rawDisplay = _extractTagText(propBlock, 'displayname');
    final displayName = (rawDisplay != null && rawDisplay.trim().isNotEmpty)
        ? _decodeXmlEntities(rawDisplay).trim()
        : _nameFromHref(href);

    final rawLength = _extractTagText(propBlock, 'getcontentlength');
    final sizeBytes = int.tryParse(rawLength?.trim() ?? '') ?? 0;

    final rawMod = _extractTagText(propBlock, 'getlastmodified');
    final lastModifiedMs = _parseLastModifiedMs(rawMod);

    final rawEtag = _extractTagText(propBlock, 'getetag');
    final etag = (rawEtag != null && rawEtag.trim().isNotEmpty)
        ? _decodeXmlEntities(rawEtag).trim()
        : null;

    results.add(
      WebDavResource(
        href: href,
        displayName: displayName,
        isDirectory: isDir,
        sizeBytes: sizeBytes < 0 ? 0 : sizeBytes,
        lastModifiedMs: lastModifiedMs,
        etag: etag,
      ),
    );
  }
  return results;
}

String _selectOkPropBlock(String responseBlock) {
  final matches = _propstatTagRe.allMatches(responseBlock).toList();
  if (matches.isEmpty) return responseBlock;
  for (final m in matches) {
    final body = m.group(1) ?? '';
    final status = _extractTagText(body, 'status') ?? '';
    if (status.isEmpty || _statusOkRe.hasMatch(status)) {
      return body;
    }
  }
  return matches.first.group(1) ?? responseBlock;
}

String? _extractTagInner(String xml, String localName) {
  final re = RegExp(
    '<(?:[A-Za-z0-9_-]+:)?$localName\\b[^>]*>([\\s\\S]*?)</(?:[A-Za-z0-9_-]+:)?$localName>',
    caseSensitive: false,
  );
  return re.firstMatch(xml)?.group(1);
}

String? _extractTagText(String xml, String localName) {
  final inner = _extractTagInner(xml, localName);
  if (inner == null) return null;
  final stripped = inner.replaceAll(
    RegExp(r'<!\[CDATA\[([\s\S]*?)\]\]>'),
    r'$1',
  );
  return stripped.trim();
}

int _parseLastModifiedMs(String? raw) {
  if (raw == null || raw.trim().isEmpty) return 0;
  final text = _decodeXmlEntities(raw).trim();
  try {
    return HttpDate.parse(text).millisecondsSinceEpoch;
  } on FormatException {
    // 兼容部分服务返回 ISO-8601 时间戳。
  }
  final iso = DateTime.tryParse(text);
  return iso?.millisecondsSinceEpoch ?? 0;
}

String _nameFromHref(String href) {
  final uri = Uri.tryParse(href);
  final rawPath = uri != null ? uri.path : href;
  var clean = rawPath;
  while (clean.endsWith('/') && clean.length > 1) {
    clean = clean.substring(0, clean.length - 1);
  }
  final last = clean.split('/').last;
  try {
    return Uri.decodeComponent(last);
  } on ArgumentError {
    return last;
  }
}

String _decodeXmlEntities(String input) {
  if (!input.contains('&')) return input;
  var out = input
      .replaceAll('&amp;', '&')
      .replaceAll('&lt;', '<')
      .replaceAll('&gt;', '>')
      .replaceAll('&quot;', '"')
      .replaceAll('&apos;', "'");
  out = out.replaceAllMapped(RegExp(r'&#x([0-9a-fA-F]+);'), (m) {
    final code = int.tryParse(m.group(1)!, radix: 16);
    return code != null ? String.fromCharCode(code) : m.group(0)!;
  });
  out = out.replaceAllMapped(RegExp(r'&#([0-9]+);'), (m) {
    final code = int.tryParse(m.group(1)!);
    return code != null ? String.fromCharCode(code) : m.group(0)!;
  });
  return out;
}
