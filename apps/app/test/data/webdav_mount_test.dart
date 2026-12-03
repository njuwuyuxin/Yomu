import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:yomu/src/data/local/external_directory_scanner.dart';
import 'package:yomu/src/data/local/external_roots_dao.dart';
import 'package:yomu/src/data/local/local_comics_storage.dart';
import 'package:yomu/src/data/local/local_reader_repository.dart';
import 'package:yomu/src/data/local/local_catalog_database.dart';
import 'package:yomu/src/data/remote_mount/mount_credential_store.dart';
import 'package:yomu/src/data/remote_mount/remote_mount_config.dart';
import 'package:yomu/src/data/remote_mount/webdav/webdav_digest_auth.dart';
import 'package:yomu/src/data/remote_mount/webdav/webdav_http_helpers.dart';
import 'package:yomu/src/data/remote_mount/webdav/webdav_mount_bridge.dart';
import 'package:yomu/src/data/remote_mount/webdav/webdav_xml_parser.dart';
import 'package:yomu_platform/yomu_platform.dart';

Uint8List _minimalPng() => Uint8List.fromList(const <int>[
  137,
  80,
  78,
  71,
  13,
  10,
  26,
  10,
  0,
  0,
  0,
  13,
  73,
  72,
  68,
  82,
  0,
  0,
  0,
  1,
  0,
  0,
  0,
  1,
  8,
  2,
  0,
  0,
  0,
  144,
  119,
  83,
  222,
  0,
  0,
  0,
  12,
  73,
  68,
  65,
  84,
  8,
  215,
  99,
  248,
  207,
  192,
  0,
  0,
  3,
  1,
  1,
  0,
  24,
  221,
  141,
  176,
  0,
  0,
  0,
  0,
  73,
  69,
  78,
  68,
  174,
  66,
  96,
  130,
]);

Uint8List _buildCbz(List<String> pageNames) {
  final pageData = _minimalPng();
  final out = BytesBuilder(copy: false);
  final cd = BytesBuilder(copy: false);

  for (final name in pageNames) {
    final offset = out.length;
    final nameBytes = utf8.encode(name);
    final lfh = ByteData(30)
      ..setUint32(0, 0x04034b50, Endian.little)
      ..setUint16(4, 20, Endian.little)
      ..setUint16(6, 0x0800, Endian.little)
      ..setUint16(8, 0, Endian.little)
      ..setUint32(18, pageData.length, Endian.little)
      ..setUint32(22, pageData.length, Endian.little)
      ..setUint16(26, nameBytes.length, Endian.little);
    out
      ..add(lfh.buffer.asUint8List())
      ..add(nameBytes)
      ..add(pageData);

    final cdfh = ByteData(46)
      ..setUint32(0, 0x02014b50, Endian.little)
      ..setUint16(4, 20, Endian.little)
      ..setUint16(6, 20, Endian.little)
      ..setUint16(8, 0x0800, Endian.little)
      ..setUint16(10, 0, Endian.little)
      ..setUint32(20, pageData.length, Endian.little)
      ..setUint32(24, pageData.length, Endian.little)
      ..setUint16(28, nameBytes.length, Endian.little)
      ..setUint32(42, offset, Endian.little);
    cd
      ..add(cdfh.buffer.asUint8List())
      ..add(nameBytes);
  }
  final cdOffset = out.length;
  final cdBytes = cd.takeBytes();
  out.add(cdBytes);

  final eocd = ByteData(22)
    ..setUint32(0, 0x06054b50, Endian.little)
    ..setUint16(8, pageNames.length, Endian.little)
    ..setUint16(10, pageNames.length, Endian.little)
    ..setUint32(12, cdBytes.length, Endian.little)
    ..setUint32(16, cdOffset, Endian.little);
  out.add(eocd.buffer.asUint8List());
  return out.takeBytes();
}

void main() {
  group('RM-03 WebDAV XML 与 Digest 认证解析', () {
    test('parseWebDavMultistatus 兼容多种命名空间、中文 URL 编码与实体转义', () {
      const xml = '''
<?xml version="1.0" encoding="utf-8"?>
<D:multistatus xmlns:D="DAV:">
  <D:response>
    <D:href>/dav/Comics/</D:href>
    <D:propstat>
      <D:prop><D:resourcetype><D:collection/></D:resourcetype></D:prop>
      <D:status>HTTP/1.1 200 OK</D:status>
    </D:propstat>
  </D:response>
  <D:response>
    <D:href>/dav/Comics/%E8%8A%99%E8%8E%89%E8%8E%B2%20%26%20Vol.01.cbz</D:href>
    <D:propstat>
      <D:prop>
        <D:displayname>芙莉莲 &amp; Vol.01.cbz</D:displayname>
        <D:resourcetype/>
        <D:getcontentlength>102400</D:getcontentlength>
        <D:getlastmodified>Mon, 30 Nov 2026 12:00:00 GMT</D:getlastmodified>
        <D:getetag>"abc-123"</D:getetag>
      </D:prop>
      <D:status>HTTP/1.1 200 OK</D:status>
    </D:propstat>
  </D:response>
</D:multistatus>''';
      final items = parseWebDavMultistatus(xml);
      expect(items, hasLength(2));
      expect(items[0].isDirectory, isTrue);
      expect(items[1].isDirectory, isFalse);
      expect(items[1].displayName, '芙莉莲 & Vol.01.cbz');
      expect(items[1].sizeBytes, 102400);
      expect(items[1].etag, '"abc-123"');
      expect(items[1].lastModifiedMs, greaterThan(0));
    });

    test('DigestChallenge 正确解析并生成符合 RFC 7616 的 Authorization 头', () {
      final challenge = DigestChallenge.tryParse(const <String>[
        'Digest realm="NAS", nonce="n123", qop="auth", algorithm=SHA-256, opaque="op1"',
      ]);
      expect(challenge, isNotNull);
      final header = challenge!.buildAuthorizationHeader(
        method: 'PROPFIND',
        uriPathAndQuery: '/dav/',
        username: 'alice',
        password: 'secret',
        nonceCount: 1,
        cnonceOverride: 'fixedcnonce12345',
      );
      expect(header, startsWith('Digest '));
      expect(header, contains('username="alice"'));
      expect(header, contains('realm="NAS"'));
      expect(header, contains('algorithm=SHA-256'));
      expect(header, contains('qop=auth'));
      expect(header, contains('nc=00000001'));
      expect(header, contains('opaque="op1"'));
    });

    test('rewriteWebDavUriToEndpoint 切换主备时正确清除/替换端口与 base path 前缀', () {
      const cfg = WebDavMountConfig(
        primaryUrl: 'http://192.168.1.10:8080/dav',
        fallbackUrl: 'https://nas.example.com/nas/webdav',
        remotePath: '/Comics',
      );

      // 主(:8080/dav) → 备(https 默认 443，/nas/webdav)：不能残留 :8080，且需替换路径前缀。
      final lanToWan = rewriteWebDavUriToEndpoint(
        rawFileUri: 'http://192.168.1.10:8080/dav/Comics/%E8%8A%99%E8%8E%89%E8%8E%B2/Vol.%2001.cbz',
        activeBaseUrl: cfg.fallbackUrl!,
        config: cfg,
        activeIsFallback: true,
      );
      expect(lanToWan.scheme, 'https');
      expect(lanToWan.host, 'nas.example.com');
      expect(lanToWan.hasPort, isFalse);
      expect(lanToWan.port, 443);
      expect(
        lanToWan.toString(),
        'https://nas.example.com/nas/webdav/Comics/%E8%8A%99%E8%8E%89%E8%8E%B2/Vol.%2001.cbz',
      );

      // 备(https 默认 443，/nas/webdav) → 主(:8080/dav)：恢复主地址端口与 base path。
      final wanToLan = rewriteWebDavUriToEndpoint(
        rawFileUri: lanToWan.toString(),
        activeBaseUrl: cfg.primaryUrl,
        config: cfg,
        activeIsFallback: false,
      );
      expect(wanToLan.scheme, 'http');
      expect(wanToLan.host, '192.168.1.10');
      expect(wanToLan.hasPort, isTrue);
      expect(wanToLan.port, 8080);
      expect(
        wanToLan.toString(),
        'http://192.168.1.10:8080/dav/Comics/%E8%8A%99%E8%8E%89%E8%8E%B2/Vol.%2001.cbz',
      );

      // 已处于活跃地址时不重复拼接 base path。
      final alreadyWan = rewriteWebDavUriToEndpoint(
        rawFileUri: lanToWan.toString(),
        activeBaseUrl: cfg.fallbackUrl!,
        config: cfg,
        activeIsFallback: true,
      );
      expect(alreadyWan.toString(), lanToWan.toString());

      // 主地址在根路径 /，备用地址在 /webdav（即使漫画目录同名叫 webdav 也不误剥离）。
      const rootToSub = WebDavMountConfig(
        primaryUrl: 'http://192.168.1.10:8080',
        fallbackUrl: 'https://nas.example.com/webdav',
      );
      final rewrittenRootToSub = rewriteWebDavUriToEndpoint(
        rawFileUri: 'http://192.168.1.10:8080/webdav/Vol.01.cbz',
        activeBaseUrl: rootToSub.fallbackUrl!,
        config: rootToSub,
        activeIsFallback: true,
      );
      expect(
        rewrittenRootToSub.toString(),
        'https://nas.example.com/webdav/webdav/Vol.01.cbz',
      );

      // 主地址有前缀 /dav，备用地址在根路径 / 且使用默认端口。
      const subToRoot = WebDavMountConfig(
        primaryUrl: 'http://192.168.1.10:8080/dav/',
        fallbackUrl: 'https://dav.example.com',
      );
      final rewrittenSubToRoot = rewriteWebDavUriToEndpoint(
        rawFileUri: 'http://192.168.1.10:8080/dav/Comics/Vol.01.cbz?v=1',
        activeBaseUrl: subToRoot.fallbackUrl!,
        config: subToRoot,
        activeIsFallback: true,
      );
      expect(rewrittenSubToRoot.hasPort, isFalse);
      expect(
        rewrittenSubToRoot.toString(),
        'https://dav.example.com/Comics/Vol.01.cbz?v=1',
      );
    });
  });

  group('RM-03 WebDAV 本地 Mock 服务器全链路集成测试', () {
    test('Basic 认证 + 中文路径 + 跨源 302 去 Auth 保留 Range + 扫描与流式读页', () async {
      final cbzBytes = _buildCbz(const <String>['001.png', '002.png']);
      String? cdnSawAuthHeader;
      String? cdnSawRangeHeader;

      // 模拟 Alist 跨源 OSS/CDN 服务器（收到 Authorization 会拒绝 400）
      final cdnServer = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => cdnServer.close(force: true));
      cdnServer.listen((HttpRequest req) async {
        cdnSawAuthHeader = req.headers.value(HttpHeaders.authorizationHeader);
        cdnSawRangeHeader = req.headers.value(HttpHeaders.rangeHeader);
        if (cdnSawAuthHeader != null) {
          req.response
            ..statusCode = HttpStatus.badRequest
            ..write('Unexpected Authorization on CDN');
          await req.response.close();
          return;
        }
        _serveRangeBytes(req, cbzBytes);
      });

      final expectedBasic = buildBasicAuthHeader('reader', 'pass123');
      final davServer = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => davServer.close(force: true));
      davServer.listen((HttpRequest req) async {
        if (req.headers.value(HttpHeaders.authorizationHeader) !=
            expectedBasic) {
          req.response
            ..statusCode = HttpStatus.unauthorized
            ..headers.set(
              HttpHeaders.wwwAuthenticateHeader,
              'Basic realm="Dav"',
            );
          await req.response.close();
          return;
        }
        final decodedPath = Uri.decodeComponent(req.uri.path);
        if (req.method == 'PROPFIND') {
          if (decodedPath == '/dav/Comics/' || decodedPath == '/dav/Comics') {
            final depth = req.headers.value('Depth') ?? '0';
            final childrenXml = depth == '0'
                ? ''
                : '''
  <d:response>
    <d:href>/dav/Comics/${Uri.encodeComponent('葬送的芙莉莲')}/</d:href>
    <d:propstat><d:prop>
      <d:displayname>葬送的芙莉莲</d:displayname>
      <d:resourcetype><d:collection/></d:resourcetype>
    </d:prop><d:status>HTTP/1.1 200 OK</d:status></d:propstat>
  </d:response>''';
            _writeXml(req, '''
<?xml version="1.0" encoding="utf-8"?>
<d:multistatus xmlns:d="DAV:">
  <d:response>
    <d:href>/dav/Comics/</d:href>
    <d:propstat><d:prop><d:resourcetype><d:collection/></d:resourcetype></d:prop>
    <d:status>HTTP/1.1 200 OK</d:status></d:propstat>
  </d:response>
  $childrenXml
</d:multistatus>''');
            return;
          }
          if (decodedPath == '/dav/Comics/葬送的芙莉莲/') {
            _writeXml(req, '''
<?xml version="1.0" encoding="utf-8"?>
<d:multistatus xmlns:d="DAV:">
  <d:response>
    <d:href>/dav/Comics/${Uri.encodeComponent('葬送的芙莉莲')}/</d:href>
    <d:propstat><d:prop><d:resourcetype><d:collection/></d:resourcetype></d:prop>
    <d:status>HTTP/1.1 200 OK</d:status></d:propstat>
  </d:response>
  <d:response>
    <d:href>/dav/Comics/${Uri.encodeComponent('葬送的芙莉莲')}/Vol.01.cbz</d:href>
    <d:propstat><d:prop>
      <d:displayname>Vol.01.cbz</d:displayname>
      <d:resourcetype/>
      <d:getcontentlength>${cbzBytes.length}</d:getcontentlength>
      <d:getlastmodified>Mon, 30 Nov 2026 12:00:00 GMT</d:getlastmodified>
      <d:getetag>"etag-vol1"</d:getetag>
    </d:prop><d:status>HTTP/1.1 200 OK</d:status></d:propstat>
  </d:response>
</d:multistatus>''');
            return;
          }
        }
        if (req.method == 'GET' &&
            decodedPath == '/dav/Comics/葬送的芙莉莲/Vol.01.cbz') {
          // 跨源 302 到 CDN 服务器
          req.response
            ..statusCode = HttpStatus.found
            ..headers.set(
              HttpHeaders.locationHeader,
              'http://127.0.0.1:${cdnServer.port}/signed/vol1.cbz',
            );
          await req.response.close();
          return;
        }
        req.response.statusCode = HttpStatus.notFound;
        await req.response.close();
      });

      final tempDir = Directory.systemTemp.createTempSync('yomu_wd_e2e_');
      addTearDown(() => tempDir.deleteSync(recursive: true));
      final db = LocalCatalogDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      final storage = LocalComicsStorage(rootResolver: () async => tempDir);

      final credStore = MountCredentialStore.inMemory();
      final bridge = WebDavMountBridge(credentials: credStore);
      const rootId = 'root_wd_e2e';
      final cfg = WebDavMountConfig(
        primaryUrl: 'http://127.0.0.1:${davServer.port}/dav',
        remotePath: '/Comics',
      );
      await credStore.save(
        rootId,
        const MountCredentials(username: 'reader', password: 'pass123'),
      );
      final root = MountedExternalRoot(
        id: rootId,
        displayName: 'Alist WebDAV',
        uriOrBookmark: cfg.toCanonicalUri(),
        kind: ExternalRootKind.webdav,
        configJson: cfg.toJsonString(),
      );
      await db.upsertMountedRoot(root);

      final scanner = ExternalDirectoryScanner(
        db: db,
        storage: storage,
        bridge: bridge,
        coverEncoder: (bytes, {required direction}) async => bytes,
      );
      final summary = await scanner.scanRoot(root);
      expect(summary.added, 1);
      expect(summary.failed, 0);
      expect(cdnSawAuthHeader, isNull);
      expect(cdnSawRangeHeader, startsWith('bytes='));

      final bookRow = (await db.booksForMountedRoot(rootId)).single;
      expect(bookRow.storageKind, 'remote_zip');
      expect(bookRow.pagesCount, 2);

      final readerRepo = LocalReaderRepository(
        db,
        storage,
        externalRoots: bridge,
      );
      addTearDown(readerRepo.dispose);
      final page2 = await readerRepo.pageImage(bookRow.id, 2);
      expect(page2, _minimalPng());
    });

    test('Digest 认证与主备双地址（LAN 失败自动切 WAN）正常工作', () async {
      final cbzBytes = _buildCbz(const <String>['001.png']);
      var digestChallenged = false;

      final wanServer = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => wanServer.close(force: true));
      wanServer.listen((HttpRequest req) async {
        final auth = req.headers.value(HttpHeaders.authorizationHeader) ?? '';
        if (!auth.startsWith('Digest ')) {
          digestChallenged = true;
          req.response
            ..statusCode = HttpStatus.unauthorized
            ..headers.set(
              HttpHeaders.wwwAuthenticateHeader,
              'Digest realm="Home", nonce="abc999", qop="auth", algorithm=MD5',
            );
          await req.response.close();
          return;
        }
        if (req.method == 'PROPFIND') {
          _writeXml(req, '''
<?xml version="1.0" encoding="utf-8"?>
<d:multistatus xmlns:d="DAV:">
  <d:response>
    <d:href>/</d:href>
    <d:propstat><d:prop><d:resourcetype><d:collection/></d:resourcetype></d:prop>
    <d:status>HTTP/1.1 200 OK</d:status></d:propstat>
  </d:response>
  <d:response>
    <d:href>/Test.cbz</d:href>
    <d:propstat><d:prop>
      <d:displayname>Test.cbz</d:displayname>
      <d:resourcetype/>
      <d:getcontentlength>${cbzBytes.length}</d:getcontentlength>
    </d:prop><d:status>HTTP/1.1 200 OK</d:status></d:propstat>
  </d:response>
</d:multistatus>''');
          return;
        }
        _serveRangeBytes(req, cbzBytes);
      });

      // 绑定并立刻关闭一个本地端口，模拟不可达的主地址（LAN）
      final deadServer = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      final deadPort = deadServer.port;
      await deadServer.close(force: true);

      final credStore = MountCredentialStore.inMemory();
      await credStore.save(
        'root_dual',
        const MountCredentials(username: 'u', password: 'p'),
      );
      final bridge = WebDavMountBridge(
        credentials: credStore,
        primaryFailoverProbeTimeout: const Duration(milliseconds: 300),
      );
      final cfg = WebDavMountConfig(
        primaryUrl: 'http://127.0.0.1:$deadPort',
        fallbackUrl: 'http://127.0.0.1:${wanServer.port}',
      );
      final root = MountedExternalRoot(
        id: 'root_dual',
        displayName: 'Dual NAS',
        uriOrBookmark: cfg.toCanonicalUri(),
        kind: ExternalRootKind.webdav,
        configJson: cfg.toJsonString(),
      );

      final entries = await bridge.listTree(root);
      expect(digestChallenged, isTrue);
      expect(entries, hasLength(1));
      expect(entries.single.name, 'Test.cbz');

      final chunk = await bridge.readFileRange(
        entries.single.uri,
        0,
        4,
        root: root,
      );
      expect(chunk, Uint8List.fromList(const <int>[0x50, 0x4B, 0x03, 0x04]));
    });

    test('主地址扫描落库后主地址下线，fileLength 与读页自动切至不同端口且不同 base path 的备用地址', () async {
      final cbzBytes = _buildCbz(const <String>['001.png', '002.png']);
      final wanRequestedPaths = <String>[];

      Future<void> serveDav(HttpRequest req, String basePrefix) async {
        final decodedPath = Uri.decodeComponent(req.uri.path);
        if (req.method == 'PROPFIND') {
          if (decodedPath == '$basePrefix/Comics/' ||
              decodedPath == '$basePrefix/Comics') {
            final depth = req.headers.value('Depth') ?? '0';
            final child = depth == '0'
                ? ''
                : '''
  <d:response>
    <d:href>$basePrefix/Comics/Vol.01.cbz</d:href>
    <d:propstat><d:prop>
      <d:displayname>Vol.01.cbz</d:displayname>
      <d:resourcetype/>
      <d:getcontentlength>${cbzBytes.length}</d:getcontentlength>
    </d:prop><d:status>HTTP/1.1 200 OK</d:status></d:propstat>
  </d:response>''';
            _writeXml(req, '''
<?xml version="1.0" encoding="utf-8"?>
<d:multistatus xmlns:d="DAV:">
  <d:response>
    <d:href>$basePrefix/Comics/</d:href>
    <d:propstat><d:prop><d:resourcetype><d:collection/></d:resourcetype></d:prop>
    <d:status>HTTP/1.1 200 OK</d:status></d:propstat>
  </d:response>
  $child
</d:multistatus>''');
            return;
          }
        }
        if (decodedPath == '$basePrefix/Comics/Vol.01.cbz') {
          if (req.method == 'HEAD') {
            req.response
              ..statusCode = HttpStatus.ok
              ..contentLength = cbzBytes.length;
            await req.response.close();
            return;
          }
          if (req.method == 'GET') {
            _serveRangeBytes(req, cbzBytes);
            return;
          }
        }
        req.response.statusCode = HttpStatus.notFound;
        await req.response.close();
      }

      final lanServer = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => lanServer.close(force: true));
      lanServer.listen((HttpRequest req) => serveDav(req, '/lan-dav'));

      final wanServer = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => wanServer.close(force: true));
      wanServer.listen((HttpRequest req) async {
        wanRequestedPaths.add('${req.method} ${req.uri.path}');
        await serveDav(req, '/wan-webdav');
      });

      final tempDir = Directory.systemTemp.createTempSync('yomu_wd_failover_');
      addTearDown(() => tempDir.deleteSync(recursive: true));
      final db = LocalCatalogDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      final storage = LocalComicsStorage(rootResolver: () async => tempDir);

      final credStore = MountCredentialStore.inMemory();
      final bridge = WebDavMountBridge(
        credentials: credStore,
        primaryFailoverProbeTimeout: const Duration(milliseconds: 300),
      );
      final cfg = WebDavMountConfig(
        primaryUrl: 'http://127.0.0.1:${lanServer.port}/lan-dav',
        fallbackUrl: 'http://127.0.0.1:${wanServer.port}/wan-webdav',
        remotePath: '/Comics',
      );
      final root = MountedExternalRoot(
        id: 'root_wd_path_switch',
        displayName: 'Dual Path NAS',
        uriOrBookmark: cfg.toCanonicalUri(),
        kind: ExternalRootKind.webdav,
        configJson: cfg.toJsonString(),
      );
      await db.upsertMountedRoot(root);

      final scanner = ExternalDirectoryScanner(
        db: db,
        storage: storage,
        bridge: bridge,
        coverEncoder: (bytes, {required direction}) async => bytes,
      );
      final summary = await scanner.scanRoot(root);
      expect(summary.added, 1);

      final bookRow = (await db.booksForMountedRoot(root.id)).single;
      expect(
        bookRow.relativePath,
        'http://127.0.0.1:${lanServer.port}/lan-dav/Comics/Vol.01.cbz',
      );

      // 主地址（LAN）此时下线，但 bridge 内仍缓存着主地址端点。
      await lanServer.close(force: true);

      // fileLength 与读页均应无感切到备用端口 + /wan-webdav 前缀。
      expect(
        await bridge.fileLength(bookRow.relativePath, root: root),
        cbzBytes.length,
      );
      final readerRepo = LocalReaderRepository(
        db,
        storage,
        externalRoots: bridge,
      );
      addTearDown(readerRepo.dispose);
      expect(await readerRepo.pageImage(bookRow.id, 2), _minimalPng());
      expect(
        wanRequestedPaths,
        containsAll(<String>[
          'HEAD /wan-webdav/Comics/Vol.01.cbz',
          'GET /wan-webdav/Comics/Vol.01.cbz',
        ]),
      );
    });

    test('服务端忽略 Range 返回超大 200 响应时立即中止防 OOM 并抛 unsupported', () async {
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));
      server.listen((HttpRequest req) async {
        req.response
          ..statusCode = HttpStatus.ok
          ..bufferOutput = false
          ..contentLength = 10 * 1024 * 1024
          ..add(Uint8List(1024));
        await req.response.flush();
      });

      final bridge = WebDavMountBridge(
        credentials: MountCredentialStore.inMemory(),
      );
      final cfg = WebDavMountConfig(
        primaryUrl: 'http://127.0.0.1:${server.port}',
      );
      final root = MountedExternalRoot(
        id: 'root_no_range',
        displayName: 'NoRange',
        uriOrBookmark: cfg.toCanonicalUri(),
        kind: ExternalRootKind.webdav,
        configJson: cfg.toJsonString(),
      );

      await expectLater(
        bridge.readFileRange(
          'http://127.0.0.1:${server.port}/huge.cbz',
          0,
          1024,
          root: root,
        ),
        throwsA(
          isA<ExternalRootException>().having(
            (e) => e.kind,
            'kind',
            ExternalRootErrorKind.unsupported,
          ),
        ),
      );
    });

    test('parseWebDavContentRange 严格解析 Content-Range 边界与非法头', () {
      expect(parseWebDavContentRange('bytes 0-99/1000'), (
        start: 0,
        end: 99,
        total: 1000,
      ));
      expect(parseWebDavContentRange('BYTES 10-19/*'), (
        start: 10,
        end: 19,
        total: null,
      ));
      expect(parseWebDavContentRange('bytes */1000'), isNull);
      expect(parseWebDavContentRange('bytes 50-40/100'), isNull);
      expect(parseWebDavContentRange('bytes 0-100/100'), isNull);
      expect(parseWebDavContentRange('items 0-9/10'), isNull);
    });

    test('HTTP 206 校验 Content-Range：错位区间/缺失头/截断响应体均拒绝，合法 EOF 截断放行', () async {
      final payload = Uint8List.fromList(List<int>.generate(100, (i) => i));
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));
      server.listen((HttpRequest req) async {
        final path = req.uri.path;
        if (path == '/wrong-offset') {
          req.response
            ..statusCode = HttpStatus.partialContent
            ..headers.set(HttpHeaders.contentRangeHeader, 'bytes 0-9/100')
            ..add(payload.sublist(0, 10));
          await req.response.close();
          return;
        }
        if (path == '/missing-header') {
          req.response
            ..statusCode = HttpStatus.partialContent
            ..add(payload.sublist(0, 10));
          await req.response.close();
          return;
        }
        if (path == '/truncated-range') {
          req.response
            ..statusCode = HttpStatus.partialContent
            ..headers.set(HttpHeaders.contentRangeHeader, 'bytes 0-4/100')
            ..add(payload.sublist(0, 5));
          await req.response.close();
          return;
        }
        if (path == '/short-body') {
          req.response
            ..statusCode = HttpStatus.partialContent
            ..headers.set(HttpHeaders.contentRangeHeader, 'bytes 0-9/100')
            ..add(payload.sublist(0, 5));
          await req.response.close();
          return;
        }
        if (path == '/eof-clamp') {
          req.response
            ..statusCode = HttpStatus.partialContent
            ..headers.set(HttpHeaders.contentRangeHeader, 'bytes 90-99/100')
            ..add(payload.sublist(90, 100));
          await req.response.close();
          return;
        }
        req.response.statusCode = HttpStatus.notFound;
        await req.response.close();
      });

      final bridge = WebDavMountBridge(
        credentials: MountCredentialStore.inMemory(),
      );
      final cfg = WebDavMountConfig(
        primaryUrl: 'http://127.0.0.1:${server.port}',
      );
      final root = MountedExternalRoot(
        id: 'root_206_check',
        displayName: 'ProxyTest',
        uriOrBookmark: cfg.toCanonicalUri(),
        kind: ExternalRootKind.webdav,
        configJson: cfg.toJsonString(),
      );

      for (final (path, offset, len) in <(String, int, int)>[
        ('/wrong-offset', 10, 10),
        ('/missing-header', 0, 10),
        ('/truncated-range', 0, 10),
        ('/short-body', 0, 10),
      ]) {
        await expectLater(
          bridge.readFileRange(
            'http://127.0.0.1:${server.port}$path',
            offset,
            len,
            root: root,
          ),
          throwsA(
            isA<ExternalRootException>().having(
              (e) => e.kind,
              'kind',
              ExternalRootErrorKind.ioError,
            ),
          ),
          reason: 'Expected $path to reject invalid 206 Content-Range',
        );
      }

      // 请求越过文件尾时，服务端合法将 end 裁剪至 total - 1 并返回完整末尾字节。
      final tail = await bridge.readFileRange(
        'http://127.0.0.1:${server.port}/eof-clamp',
        90,
        100,
        root: root,
      );
      expect(tail, payload.sublist(90, 100));
    });

    test('WebDAV 子目录遍历沿 href 前进，服务端改写或省略 displayname 时仍能完整扫描不 404', () async {
      final cbzBytes = _buildCbz(const <String>['001.png']);
      final requestedPaths = <String>[];

      final davServer = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => davServer.close(force: true));
      davServer.listen((HttpRequest req) async {
        final decodedPath = Uri.decodeComponent(req.uri.path);
        requestedPaths.add('${req.method} $decodedPath');
        if (req.method == 'PROPFIND') {
          if (decodedPath == '/dav/Comics/' || decodedPath == '/dav/Comics') {
            final depth = req.headers.value('Depth') ?? '0';
            final child = depth == '0'
                ? ''
                : '''
  <d:response>
    <d:href>/dav/Comics/dir_real_01</d:href>
    <d:propstat><d:prop>
      <d:displayname>Renamed Display Folder</d:displayname>
      <d:resourcetype><d:collection/></d:resourcetype>
    </d:prop><d:status>HTTP/1.1 200 OK</d:status></d:propstat>
  </d:response>''';
            _writeXml(req, '''
<?xml version="1.0" encoding="utf-8"?>
<d:multistatus xmlns:d="DAV:">
  <d:response>
    <d:href>/dav/Comics/</d:href>
    <d:propstat><d:prop><d:resourcetype><d:collection/></d:resourcetype></d:prop>
    <d:status>HTTP/1.1 200 OK</d:status></d:propstat>
  </d:response>
  $child
</d:multistatus>''');
            return;
          }
          if (decodedPath == '/dav/Comics/dir_real_01/') {
            _writeXml(req, '''
<?xml version="1.0" encoding="utf-8"?>
<d:multistatus xmlns:d="DAV:">
  <d:response>
    <d:href>/dav/Comics/dir_real_01/</d:href>
    <d:propstat><d:prop><d:resourcetype><d:collection/></d:resourcetype></d:prop>
    <d:status>HTTP/1.1 200 OK</d:status></d:propstat>
  </d:response>
  <d:response>
    <d:href>/dav/Comics/dir_real_01/vol_01.cbz</d:href>
    <d:propstat><d:prop>
      <d:displayname>Volume One Without Ext</d:displayname>
      <d:resourcetype/>
      <d:getcontentlength>${cbzBytes.length}</d:getcontentlength>
    </d:prop><d:status>HTTP/1.1 200 OK</d:status></d:propstat>
  </d:response>
  <d:response>
    <d:href>/dav/Comics/dir_real_01/vol_02.cbz</d:href>
    <d:propstat><d:prop>
      <d:resourcetype/>
      <d:getcontentlength>${cbzBytes.length}</d:getcontentlength>
    </d:prop><d:status>HTTP/1.1 200 OK</d:status></d:propstat>
  </d:response>
</d:multistatus>''');
            return;
          }
        }
        req.response.statusCode = HttpStatus.notFound;
        await req.response.close();
      });

      final bridge = WebDavMountBridge(
        credentials: MountCredentialStore.inMemory(),
      );
      final cfg = WebDavMountConfig(
        primaryUrl: 'http://127.0.0.1:${davServer.port}/dav',
        remotePath: '/Comics',
      );
      final root = MountedExternalRoot(
        id: 'root_href_traverse',
        displayName: 'Href Test',
        uriOrBookmark: cfg.toCanonicalUri(),
        kind: ExternalRootKind.webdav,
        configJson: cfg.toJsonString(),
      );

      final entries = await bridge.listTree(root);
      final files = entries.where((e) => !e.isDirectory).toList();
      expect(
        files.map((e) => e.name),
        containsAll(<String>['vol_01.cbz', 'vol_02.cbz']),
      );
      expect(
        files.map((e) => e.relativePath),
        containsAll(<String>[
          'dir_real_01/vol_01.cbz',
          'dir_real_01/vol_02.cbz',
        ]),
      );
      expect(
        requestedPaths,
        isNot(contains(contains('Renamed Display Folder'))),
      );
      expect(
        webDavRemotePathFromHref(
          baseUrl: cfg.primaryUrl,
          resourceHref:
              'http://127.0.0.1:${davServer.port}/dav/Comics/dir_real_01/',
        ),
        '/Comics/dir_real_01',
      );
    });

    test('主地址 TCP 握手成功但不响应时，探测按短超时快速失败并切到备用地址', () async {
      final cbzBytes = _buildCbz(const <String>['001.png']);
      final acceptedSockets = <Socket>[];
      // 模拟黑洞服务器：TCP 建连立即成功，但永远不回 HTTP 响应头。
      final stallServer = await ServerSocket.bind(
        InternetAddress.loopbackIPv4,
        0,
      );
      stallServer.listen(acceptedSockets.add);
      addTearDown(() async {
        for (final s in acceptedSockets) {
          s.destroy();
        }
        await stallServer.close();
      });

      final wanServer = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => wanServer.close(force: true));
      wanServer.listen((HttpRequest req) async {
        if (req.method == 'PROPFIND') {
          _writeXml(req, '''
<?xml version="1.0" encoding="utf-8"?>
<d:multistatus xmlns:d="DAV:">
  <d:response>
    <d:href>/</d:href>
    <d:propstat><d:prop><d:resourcetype><d:collection/></d:resourcetype></d:prop>
    <d:status>HTTP/1.1 200 OK</d:status></d:propstat>
  </d:response>
  <d:response>
    <d:href>/Fallback.cbz</d:href>
    <d:propstat><d:prop>
      <d:displayname>Fallback.cbz</d:displayname>
      <d:resourcetype/>
      <d:getcontentlength>${cbzBytes.length}</d:getcontentlength>
    </d:prop><d:status>HTTP/1.1 200 OK</d:status></d:propstat>
  </d:response>
</d:multistatus>''');
          return;
        }
        _serveRangeBytes(req, cbzBytes);
      });

      final bridge = WebDavMountBridge(
        credentials: MountCredentialStore.inMemory(),
        primaryFailoverProbeTimeout: const Duration(milliseconds: 250),
      );
      final cfg = WebDavMountConfig(
        primaryUrl: 'http://127.0.0.1:${stallServer.port}',
        fallbackUrl: 'http://127.0.0.1:${wanServer.port}',
      );
      final root = MountedExternalRoot(
        id: 'root_stall_failover',
        displayName: 'Stall Failover',
        uriOrBookmark: cfg.toCanonicalUri(),
        kind: ExternalRootKind.webdav,
        configJson: cfg.toJsonString(),
      );

      final sw = Stopwatch()..start();
      final entries = await bridge.listTree(root);
      sw.stop();

      expect(entries.single.name, 'Fallback.cbz');
      // 必须在短超时窗口内切换成功，而不是卡死到 25 秒请求超时。
      expect(sw.elapsedMilliseconds, lessThan(3000));
    });
  });
}

void _writeXml(HttpRequest req, String body) {
  final encoded = utf8.encode(body);
  req.response
    ..statusCode = 207
    ..headers.contentType = ContentType('application', 'xml', charset: 'utf-8')
    ..contentLength = encoded.length
    ..add(encoded);
  req.response.close();
}

void _serveRangeBytes(HttpRequest req, Uint8List data) {
  final range = req.headers.value(HttpHeaders.rangeHeader);
  if (range != null && range.startsWith('bytes=')) {
    final parts = range.substring(6).split('-');
    final start = int.parse(parts[0]);
    final end = parts[1].isEmpty
        ? data.length - 1
        : int.parse(parts[1]).clamp(start, data.length - 1);
    final slice = Uint8List.sublistView(data, start, end + 1);
    req.response
      ..statusCode = HttpStatus.partialContent
      ..headers.set(
        HttpHeaders.contentRangeHeader,
        'bytes $start-$end/${data.length}',
      )
      ..contentLength = slice.length
      ..add(slice);
    req.response.close();
    return;
  }
  req.response
    ..statusCode = HttpStatus.ok
    ..contentLength = data.length
    ..add(data);
  req.response.close();
}
