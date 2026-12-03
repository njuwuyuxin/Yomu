import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:komga_api/komga_api.dart' show ServerCertificate, TlsTrust;
import 'package:yomu/src/data/remote_mount/remote_mount_config.dart';
import 'package:yomu/src/data/remote_mount/webdav/webdav_http_helpers.dart';
import 'package:yomu/src/data/remote_mount/webdav/webdav_transport.dart';
import 'package:yomu/src/data/remote_mount/webdav/webdav_xml_parser.dart';
import 'package:yomu_platform/yomu_platform.dart';

/// WebDAV 连接测试结果（含证书探测与 Range 支持探测）。
final class WebDavProbeResult {
  const WebDavProbeResult({
    required this.ok,
    this.rangeSupported = true,
    this.errorKind,
    this.errorMessage = '',
    this.untrustedCertificate,
  });

  final bool ok;
  final bool rangeSupported;
  final ExternalRootErrorKind? errorKind;
  final String errorMessage;
  final ServerCertificate? untrustedCertificate;
}

/// 纯 Dart RFC 4918 WebDAV 客户端（高层目录枚举、BFS 递归遍历与区间流式读）。
final class WebDavClient {
  WebDavClient({
    Duration connectTimeout = const Duration(seconds: 8),
    Duration requestTimeout = const Duration(seconds: 25),
  }) : _transport = WebDavTransport(
         connectTimeout: connectTimeout,
         requestTimeout: requestTimeout,
       );

  static const String _propfindBody =
      '<?xml version="1.0" encoding="utf-8"?>'
      '<d:propfind xmlns:d="DAV:"><d:prop>'
      '<d:displayname/><d:resourcetype/>'
      '<d:getcontentlength/><d:getlastmodified/><d:getetag/>'
      '</d:prop></d:propfind>';

  final WebDavTransport _transport;

  /// 探测单个 WebDAV 端点连通性、认证与自签名证书指纹。
  Future<WebDavProbeResult> probe({
    required String baseUrl,
    required String remotePath,
    required MountCredentials credentials,
    TlsTrust? tlsTrust,
    Duration? timeoutOverride,
  }) async {
    final trust = tlsTrust ?? TlsTrust.probe();
    final target = resolveWebDavDirectoryUri(baseUrl, remotePath);
    try {
      final resp = await _transport.send(
        method: 'PROPFIND',
        uri: target,
        credentials: credentials,
        trust: trust,
        headers: const <String, String>{
          'Depth': '0',
          'Content-Type': 'application/xml; charset=utf-8',
        },
        bodyBytes: utf8.encode(_propfindBody),
        connectTimeoutOverride: timeoutOverride,
        requestTimeoutOverride: timeoutOverride,
      );
      if (resp.statusCode == 207 ||
          (resp.statusCode >= 200 && resp.statusCode < 300)) {
        final acceptRanges =
            resp.headers.value(HttpHeaders.acceptRangesHeader)?.toLowerCase() ??
            '';
        return WebDavProbeResult(
          ok: true,
          rangeSupported: acceptRanges != 'none',
        );
      }
      return WebDavProbeResult(
        ok: false,
        errorKind: mapWebDavHttpStatus(resp.statusCode),
        errorMessage: 'HTTP ${resp.statusCode}',
      );
    } on ExternalRootException catch (error) {
      return WebDavProbeResult(
        ok: false,
        errorKind: error.kind,
        errorMessage: error.message,
        untrustedCertificate: trust.presented,
      );
    }
  }

  /// 枚举指定远程目录的直接子项（`PROPFIND Depth: 1`，用于目录浏览器与 BFS 遍历）。
  Future<List<WebDavResource>> listChildren({
    required String baseUrl,
    required String remotePath,
    required MountCredentials credentials,
    TlsTrust? tlsTrust,
    Duration? connectTimeoutOverride,
    Duration? requestTimeoutOverride,
  }) => _listChildrenAtUri(
    target: resolveWebDavDirectoryUri(baseUrl, remotePath),
    credentials: credentials,
    trust: tlsTrust ?? TlsTrust.strict(),
    connectTimeoutOverride: connectTimeoutOverride,
    requestTimeoutOverride: requestTimeoutOverride,
  );

  Future<List<WebDavResource>> _listChildrenAtUri({
    required Uri target,
    required MountCredentials credentials,
    required TlsTrust trust,
    Duration? connectTimeoutOverride,
    Duration? requestTimeoutOverride,
  }) async {
    final resp = await _transport.send(
      method: 'PROPFIND',
      uri: target,
      credentials: credentials,
      trust: trust,
      headers: const <String, String>{
        'Depth': '1',
        'Content-Type': 'application/xml; charset=utf-8',
      },
      bodyBytes: utf8.encode(_propfindBody),
      connectTimeoutOverride: connectTimeoutOverride,
      requestTimeoutOverride: requestTimeoutOverride,
    );
    if (resp.statusCode != 207 &&
        !(resp.statusCode >= 200 && resp.statusCode < 300)) {
      throw ExternalRootException(
        mapWebDavHttpStatus(resp.statusCode),
        'PROPFIND ${target.path} failed with HTTP ${resp.statusCode}',
      );
    }
    final xml = utf8.decode(resp.body, allowMalformed: true);
    final parsed = parseWebDavMultistatus(xml);
    final selfNorm = normalizeWebDavDecodedPath(target.path);

    final children = <WebDavResource>[];
    for (final item in parsed) {
      final rawResolved = resolveWebDavHrefUri(target, item.href);
      final resolved = item.isDirectory
          ? ensureWebDavDirectoryUri(rawResolved)
          : rawResolved;
      final itemNorm = normalizeWebDavDecodedPath(resolved.path);
      if (itemNorm == selfNorm) continue;
      final hrefName = lastWebDavDecodedSegment(resolved.path);
      if (hrefName.isEmpty ||
          hrefName.startsWith('.') ||
          hrefName == '__MACOSX') {
        continue;
      }
      final display =
          item.displayName.isNotEmpty && !item.displayName.contains('/')
          ? item.displayName
          : hrefName;
      if (display.startsWith('.') || display == '__MACOSX') continue;
      children.add(
        WebDavResource(
          href: resolved.toString(),
          displayName: display,
          isDirectory: item.isDirectory,
          sizeBytes: item.sizeBytes,
          lastModifiedMs: item.lastModifiedMs,
          etag: item.etag,
        ),
      );
    }
    return children;
  }

  /// 通过 `Depth: 1` 广度优先遍历整个挂载子树，输出与本地挂载完全一致的 [ExternalTreeEntry] 列表。
  ///
  /// 子目录递归直接沿服务端返回的 `href` 前进（绝不拿可被改写或省略的 `displayname` 拼 URL），
  /// [maxDepth] 是安全上限（默认 64 层，覆盖常见 `作者/系列/卷/话/页` 深层结构）。
  /// 超过上限时**抛 [ExternalRootErrorKind.treeIncomplete]** 而不是静默截断：
  /// 增量扫描会据此保留已有索引，绝不把没枚举到的书当成已删除。
  Future<List<ExternalTreeEntry>> listTree({
    required String baseUrl,
    required String remotePath,
    required MountCredentials credentials,
    TlsTrust? tlsTrust,
    int maxDepth = 64,
    int concurrency = 3,
  }) async {
    final trust = tlsTrust ?? TlsTrust.strict();
    final rootUri = resolveWebDavDirectoryUri(baseUrl, remotePath);
    final queue = <({Uri uri, String relPrefix, int depth})>[
      (uri: rootUri, relPrefix: '', depth: 0),
    ];
    final visited = <String>{normalizeWebDavDecodedPath(rootUri.path)};
    final results = <ExternalTreeEntry>[];
    var depthLimited = false;

    while (queue.isNotEmpty) {
      final batch = <({Uri uri, String relPrefix, int depth})>[];
      while (queue.isNotEmpty && batch.length < concurrency) {
        batch.add(queue.removeAt(0));
      }
      final lists = await Future.wait<List<WebDavResource>>(
        <Future<List<WebDavResource>>>[
          for (final node in batch)
            _listChildrenAtUri(
              target: node.uri,
              credentials: credentials,
              trust: trust,
            ),
        ],
      );

      for (var i = 0; i < batch.length; i++) {
        final parent = batch[i];
        for (final item in lists[i]) {
          final itemUri = Uri.parse(item.href);
          final hrefSegment = lastWebDavDecodedSegment(itemUri.path);
          final segment = hrefSegment.isNotEmpty
              ? hrefSegment
              : item.displayName;
          final relPath = parent.relPrefix.isEmpty
              ? segment
              : '${parent.relPrefix}/$segment';
          results.add(
            ExternalTreeEntry(
              uri: item.href,
              relativePath: relPath,
              name: segment,
              isDirectory: item.isDirectory,
              sizeBytes: item.sizeBytes,
              lastModifiedMs: item.lastModifiedMs,
              etag: item.etag,
            ),
          );
          if (item.isDirectory && parent.depth < maxDepth) {
            final childUri = ensureWebDavDirectoryUri(itemUri);
            final childKey = normalizeWebDavDecodedPath(childUri.path);
            if (visited.add(childKey)) {
              queue.add((
                uri: childUri,
                relPrefix: relPath,
                depth: parent.depth + 1,
              ));
            }
          } else if (item.isDirectory) {
            depthLimited = true;
          }
        }
      }
    }
    if (depthLimited) {
      throw ExternalRootException(
        ExternalRootErrorKind.treeIncomplete,
        'Remote tree exceeds the $maxDepth level depth limit',
      );
    }
    return results;
  }

  /// 获取远程文件总字节数（优先 `HEAD`，缺失时回退 `Range: bytes=0-0` 解析 `Content-Range`）。
  Future<int?> fileLength({
    required Uri fileUri,
    required MountCredentials credentials,
    TlsTrust? tlsTrust,
  }) async {
    final trust = tlsTrust ?? TlsTrust.strict();
    final head = await _transport.send(
      method: 'HEAD',
      uri: fileUri,
      credentials: credentials,
      trust: trust,
    );
    if (head.statusCode >= 200 && head.statusCode < 300) {
      final len = head.headers.contentLength;
      if (len >= 0) return len;
    }
    final probe = await _transport.send(
      method: 'GET',
      uri: fileUri,
      credentials: credentials,
      trust: trust,
      headers: const <String, String>{HttpHeaders.rangeHeader: 'bytes=0-0'},
      maxBodyBytes: WebDavTransport.max200FallbackBytes,
    );
    final contentRange = probe.headers.value(HttpHeaders.contentRangeHeader);
    if (contentRange != null) {
      final total = parseWebDavContentRangeTotal(contentRange);
      if (total != null) return total;
    }
    if (probe.statusCode == 200 && probe.body.isNotEmpty) {
      return probe.body.length;
    }
    return null;
  }

  /// 按字节区间读取远程文件 `[offset, offset + length)`（兼容跨源 302 与防 200 爆内存）。
  Future<Uint8List> readRange({
    required Uri fileUri,
    required int offset,
    required int length,
    required MountCredentials credentials,
    TlsTrust? tlsTrust,
  }) async {
    if (length <= 0) return Uint8List(0);
    final trust = tlsTrust ?? TlsTrust.strict();
    final endByte = offset + length - 1;
    final resp = await _transport.send(
      method: 'GET',
      uri: fileUri,
      credentials: credentials,
      trust: trust,
      headers: <String, String>{
        HttpHeaders.rangeHeader: 'bytes=$offset-$endByte',
      },
      expectPartialContent: true,
      maxBodyBytes: length + 64 * 1024,
    );
    if (resp.statusCode == 206) {
      return verifyWebDavPartialContentResponse(
        headers: resp.headers,
        body: resp.body,
        fileUri: fileUri,
        requestedStart: offset,
        requestedEnd: endByte,
      );
    }
    if (resp.statusCode == 416) return Uint8List(0);
    if (resp.statusCode == 200) {
      if (offset >= resp.body.length) return Uint8List(0);
      final sliceEnd = (offset + length).clamp(offset, resp.body.length);
      return Uint8List.fromList(
        Uint8List.sublistView(resp.body, offset, sliceEnd),
      );
    }
    throw ExternalRootException(
      mapWebDavHttpStatus(resp.statusCode),
      'Range GET ${fileUri.path} failed with HTTP ${resp.statusCode}',
    );
  }
}
