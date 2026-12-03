import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:yomu/l10n/app_localizations.dart';
import 'package:yomu/src/data/local/local_comics_storage.dart';
import 'package:yomu/src/data/local/local_catalog_database.dart';
import 'package:yomu/src/data/local/external_roots_dao.dart';
import 'package:yomu/src/data/remote_mount/mount_credential_store.dart';
import 'package:yomu/src/providers/local_library_center_provider.dart';
import 'package:yomu/src/providers/progress_providers.dart';
import 'package:yomu/src/providers/source_registry_provider.dart';
import 'package:yomu/src/screens/local_library_center_screen.dart';
import 'package:yomu_design_system/yomu_design_system.dart';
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

Uint8List _buildCbz() {
  final data = _minimalPng();
  final nameBytes = utf8.encode('001.png');
  final out = BytesBuilder(copy: false);
  final lfh = ByteData(30)
    ..setUint32(0, 0x04034b50, Endian.little)
    ..setUint16(4, 20, Endian.little)
    ..setUint16(6, 0x0800, Endian.little)
    ..setUint32(18, data.length, Endian.little)
    ..setUint32(22, data.length, Endian.little)
    ..setUint16(26, nameBytes.length, Endian.little);
  out
    ..add(lfh.buffer.asUint8List())
    ..add(nameBytes)
    ..add(data);
  final cdOffset = out.length;
  final cdfh = ByteData(46)
    ..setUint32(0, 0x02014b50, Endian.little)
    ..setUint16(4, 20, Endian.little)
    ..setUint16(6, 20, Endian.little)
    ..setUint16(8, 0x0800, Endian.little)
    ..setUint32(20, data.length, Endian.little)
    ..setUint32(24, data.length, Endian.little)
    ..setUint16(28, nameBytes.length, Endian.little)
    ..setUint32(42, 0, Endian.little);
  out
    ..add(cdfh.buffer.asUint8List())
    ..add(nameBytes);
  final cdSize = out.length - cdOffset;
  final eocd = ByteData(22)
    ..setUint32(0, 0x06054b50, Endian.little)
    ..setUint16(8, 1, Endian.little)
    ..setUint16(10, 1, Endian.little)
    ..setUint32(12, cdSize, Endian.little)
    ..setUint32(16, cdOffset, Endian.little);
  out.add(eocd.buffer.asUint8List());
  return out.takeBytes();
}

void main() {
  testWidgets('RM-05 挂载 WebDAV 目录：测试连接 → 浏览目录树 → 保存扫描 → 展示与编辑', (
    WidgetTester tester,
  ) async {
    final prevOverrides = HttpOverrides.current;
    HttpOverrides.global = null;
    addTearDown(() => HttpOverrides.global = prevOverrides);

    final cbz = _buildCbz();
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() => server.close(force: true));
    server.listen((HttpRequest req) async {
      final path = Uri.decodeComponent(req.uri.path);
      if (req.method == 'PROPFIND') {
        final String body;
        if (path == '/' || path.isEmpty) {
          body = '''
<?xml version="1.0" encoding="utf-8"?>
<d:multistatus xmlns:d="DAV:">
  <d:response><d:href>/</d:href><d:propstat><d:prop><d:resourcetype><d:collection/></d:resourcetype></d:prop><d:status>HTTP/1.1 200 OK</d:status></d:propstat></d:response>
  <d:response><d:href>/Manga/</d:href><d:propstat><d:prop><d:displayname>Manga</d:displayname><d:resourcetype><d:collection/></d:resourcetype></d:prop><d:status>HTTP/1.1 200 OK</d:status></d:propstat></d:response>
</d:multistatus>''';
        } else {
          body =
              '''
<?xml version="1.0" encoding="utf-8"?>
<d:multistatus xmlns:d="DAV:">
  <d:response><d:href>/Manga/</d:href><d:propstat><d:prop><d:resourcetype><d:collection/></d:resourcetype></d:prop><d:status>HTTP/1.1 200 OK</d:status></d:propstat></d:response>
  <d:response><d:href>/Manga/Vol.01.cbz</d:href><d:propstat><d:prop><d:displayname>Vol.01.cbz</d:displayname><d:resourcetype/><d:getcontentlength>${cbz.length}</d:getcontentlength></d:prop><d:status>HTTP/1.1 200 OK</d:status></d:propstat></d:response>
</d:multistatus>''';
        }
        final encoded = utf8.encode(body);
        req.response
          ..statusCode = 207
          ..contentLength = encoded.length
          ..add(encoded);
        await req.response.close();
        return;
      }
      final range = req.headers.value(HttpHeaders.rangeHeader);
      if (range != null && range.startsWith('bytes=')) {
        final parts = range.substring(6).split('-');
        final start = int.parse(parts[0]);
        final end = int.parse(parts[1]).clamp(start, cbz.length - 1);
        final slice = Uint8List.sublistView(cbz, start, end + 1);
        req.response
          ..statusCode = HttpStatus.partialContent
          ..headers.set(
            HttpHeaders.contentRangeHeader,
            'bytes $start-$end/${cbz.length}',
          )
          ..contentLength = slice.length
          ..add(slice);
        await req.response.close();
        return;
      }
      req.response
        ..statusCode = HttpStatus.ok
        ..contentLength = cbz.length
        ..add(cbz);
      await req.response.close();
    });

    final tempDir = Directory.systemTemp.createTempSync('yomu_rm05_ui_');
    addTearDown(() => tempDir.deleteSync(recursive: true));
    final db = LocalCatalogDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    final storage = LocalComicsStorage(rootResolver: () async => tempDir);
    final creds = MountCredentialStore.inMemory();

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          localCatalogDatabaseProvider.overrideWithValue(db),
          localComicsStorageProvider.overrideWithValue(storage),
          mountCredentialStoreProvider.overrideWithValue(creds),
          externalDirectoryScannerProvider.overrideWith(
            (Ref ref) => ExternalDirectoryScanner(
              db: db,
              storage: storage,
              bridge: ref.watch(externalRootsBridgeProvider),
              coverEncoder: (bytes, {required direction}) async => bytes,
            ),
          ),
        ],
        child: MaterialApp(
          theme: AppTheme.light(),
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: const LocalLibraryCenterScreen(),
        ),
      ),
    );
    await tester.pumpAndSettle();

    // 打开「挂载网络目录」弹窗
    await tester.tap(find.byKey(const Key('local-center-mount-remote')));
    await tester.pumpAndSettle();

    Future<void> pumpUntilFound(Finder finder) async {
      final deadline = DateTime.now().add(const Duration(seconds: 15));
      while (finder.evaluate().isEmpty && DateTime.now().isBefore(deadline)) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 50)),
        );
        await tester.pump();
      }
      await tester.pumpAndSettle();
    }

    // 输入本地 Mock WebDAV 地址并点击「浏览目录」
    await tester.enterText(
      find.byKey(const Key('remote-mount-primary-url')),
      'http://127.0.0.1:${server.port}',
    );
    await tester.ensureVisible(
      find.byKey(const Key('remote-mount-browse-btn')),
    );
    await tester.tap(find.byKey(const Key('remote-mount-browse-btn')));
    await pumpUntilFound(find.byKey(const Key('remote-dir-item-Manga')));

    // 进入 /Manga 子目录并选择当前目录
    expect(find.byKey(const Key('remote-dir-item-Manga')), findsOneWidget);
    await tester.tap(find.byKey(const Key('remote-dir-item-Manga')));
    await pumpUntilFound(find.byKey(const Key('remote-dir-up')));

    await tester.tap(find.byKey(const Key('remote-dir-select-current')));
    await tester.pumpAndSettle();

    // 保存挂载并触发首次扫描
    await tester.ensureVisible(find.byKey(const Key('remote-mount-save-btn')));
    await tester.tap(find.byKey(const Key('remote-mount-save-btn')));
    await pumpUntilFound(find.byKey(const Key('local-center-scan-summary')));

    final roots = await tester.runAsync(db.allMountedRoots);
    expect(roots, hasLength(1));
    expect(roots!.single.kind, ExternalRootKind.webdav.name);
    expect(roots.single.displayName, 'Manga');
    expect(roots.single.booksCount, 1);

    // 列表中显示已挂载的 WebDAV 根且带编辑按钮、隐藏 .nomedia 按钮
    await tester.scrollUntilVisible(
      find.byKey(Key('mounted-root-${roots.single.id}')),
      200,
    );
    expect(find.byKey(Key('mounted-root-${roots.single.id}')), findsOneWidget);
    expect(find.byKey(Key('root-edit-${roots.single.id}')), findsOneWidget);
    expect(find.byKey(Key('root-nomedia-${roots.single.id}')), findsNothing);
  });

  testWidgets('RM-07 挂载 SMB 目录：切换 SMB 协议 → 浏览子目录 → 保存并扫描', (
    WidgetTester tester,
  ) async {
    final cbz = _buildCbz();
    final fakeSmb = _UiFakeSmbBridge(cbz);
    final tempDir = Directory.systemTemp.createTempSync('yomu_rm07_ui_');
    addTearDown(() => tempDir.deleteSync(recursive: true));
    final db = LocalCatalogDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    final storage = LocalComicsStorage(rootResolver: () async => tempDir);
    final creds = MountCredentialStore.inMemory();

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          localCatalogDatabaseProvider.overrideWithValue(db),
          localComicsStorageProvider.overrideWithValue(storage),
          mountCredentialStoreProvider.overrideWithValue(creds),
          smbBridgeProvider.overrideWithValue(fakeSmb),
          externalDirectoryScannerProvider.overrideWith(
            (Ref ref) => ExternalDirectoryScanner(
              db: db,
              storage: storage,
              bridge: ref.watch(externalRootsBridgeProvider),
              coverEncoder: (bytes, {required direction}) async => bytes,
            ),
          ),
        ],
        child: MaterialApp(
          theme: AppTheme.light(),
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: const LocalLibraryCenterScreen(),
        ),
      ),
    );
    await tester.pumpAndSettle();

    Future<void> pumpUntilFound(Finder finder) async {
      final deadline = DateTime.now().add(const Duration(seconds: 15));
      while (finder.evaluate().isEmpty && DateTime.now().isBefore(deadline)) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 50)),
        );
        await tester.pump();
      }
      await tester.pumpAndSettle();
    }

    await tester.tap(find.byKey(const Key('local-center-mount-remote')));
    await tester.pumpAndSettle();

    // 切换到 SMB 协议
    await tester.tap(find.text('SMB'));
    await tester.pumpAndSettle();

    await tester.enterText(
      find.byKey(const Key('remote-mount-smb-host')),
      '192.168.1.50',
    );
    await tester.enterText(
      find.byKey(const Key('remote-mount-smb-share')),
      'Media',
    );
    await tester.ensureVisible(
      find.byKey(const Key('remote-mount-browse-btn')),
    );
    await tester.tap(find.byKey(const Key('remote-mount-browse-btn')));
    await pumpUntilFound(find.byKey(const Key('remote-dir-item-Comics')));

    await tester.tap(find.byKey(const Key('remote-dir-item-Comics')));
    await pumpUntilFound(find.byKey(const Key('remote-dir-up')));

    await tester.tap(find.byKey(const Key('remote-dir-select-current')));
    await tester.pumpAndSettle();

    await tester.ensureVisible(find.byKey(const Key('remote-mount-save-btn')));
    await tester.tap(find.byKey(const Key('remote-mount-save-btn')));
    await pumpUntilFound(find.byKey(const Key('local-center-scan-summary')));

    final roots = await tester.runAsync(db.allMountedRoots);
    expect(roots, hasLength(1));
    expect(roots!.single.kind, ExternalRootKind.smb.name);
    expect(roots.single.displayName, 'Comics');
    expect(roots.single.booksCount, 1);
  });
}

final class _UiFakeSmbBridge implements SmbBridge {
  _UiFakeSmbBridge(this._cbz);

  final Uint8List _cbz;

  @override
  Future<bool> testConnection(
    SmbConnectionParams params, {
    String remotePath = '/',
  }) async => true;

  @override
  Future<List<SmbShareInfo>> listShares(SmbConnectionParams params) async =>
      const <SmbShareInfo>[SmbShareInfo(name: 'Media')];

  @override
  Future<List<SmbEntryInfo>> listDirectory(
    SmbConnectionParams params, {
    String remotePath = '/',
    bool recursive = false,
  }) async {
    if (!recursive && remotePath == '/') {
      return const <SmbEntryInfo>[
        SmbEntryInfo(relativePath: 'Comics', name: 'Comics', isDirectory: true),
      ];
    }
    return <SmbEntryInfo>[
      SmbEntryInfo(
        relativePath: 'Vol.01.cbz',
        name: 'Vol.01.cbz',
        isDirectory: false,
        sizeBytes: _cbz.length,
        lastModifiedMs: 1700000000000,
      ),
    ];
  }

  @override
  ExternalTreeListingStatus lastListingStatus(String rootId) =>
      const ExternalTreeListingStatus();

  @override
  Future<int?> fileLength(
    SmbConnectionParams params,
    String relativePath,
  ) async => _cbz.length;

  @override
  Future<Uint8List?> readFileRange(
    SmbConnectionParams params,
    String relativePath,
    int offset,
    int length,
  ) async {
    if (offset >= _cbz.length) return Uint8List(0);
    final end = (offset + length).clamp(offset, _cbz.length);
    return Uint8List.fromList(Uint8List.sublistView(_cbz, offset, end));
  }

  @override
  Future<void> closeSession(String rootId) async {}
}
