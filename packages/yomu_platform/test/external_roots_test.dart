import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:yomu_platform/yomu_platform.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('LMB-08 ExternalRootsBridge', () {
    test('localDirectory 支持扫描、.nomedia 创建、.icloud 占位识别与原位区间读取', () async {
      final temp = Directory.systemTemp.createTempSync('yomu_ext_root_');
      addTearDown(() => temp.deleteSync(recursive: true));

      final sub = Directory('${temp.path}/Frieren')..createSync();
      final cbz = File('${sub.path}/Vol.1.cbz')
        ..writeAsBytesSync(Uint8List.fromList(<int>[10, 20, 30, 40, 50, 60]));
      File('${sub.path}/.Vol.2.cbz.icloud').writeAsBytesSync(<int>[1, 2]);
      File('${sub.path}/.hidden.jpg').writeAsBytesSync(<int>[1, 2]);
      final macOs = Directory('${temp.path}/__MACOSX/Frieren')
        ..createSync(recursive: true);
      File('${macOs.path}/Vol.1.cbz').writeAsBytesSync(<int>[1, 2]);
      final hiddenSub = Directory('${temp.path}/.secret')..createSync();
      File('${hiddenSub.path}/.Ghost.cbz.icloud').writeAsBytesSync(<int>[1, 2]);

      final bridge = ChannelExternalRootsBridge();
      final root = MountedExternalRoot(
        id: 'r1',
        displayName: 'Comics',
        uriOrBookmark: temp.path,
        kind: ExternalRootKind.localDirectory,
      );

      expect(await bridge.checkPermission(root), isTrue);
      expect(await bridge.ensureNomedia(root), isTrue);
      expect(File('${temp.path}/.nomedia').existsSync(), isTrue);

      final entries = await bridge.listTree(root);
      final files = entries.where((e) => !e.isDirectory).toList();
      expect(files, hasLength(2));

      final vol1 = files.firstWhere((e) => e.name == 'Vol.1.cbz');
      expect(vol1.relativePath, 'Frieren/Vol.1.cbz');
      expect(vol1.isCloudPlaceholder, isFalse);

      final vol2 = files.firstWhere((e) => e.name == 'Vol.2.cbz');
      expect(vol2.relativePath, 'Frieren/Vol.2.cbz');
      expect(vol2.isCloudPlaceholder, isTrue);

      expect(await bridge.fileLength(cbz.path, root: root), 6);
      expect(
        await bridge.readFileRange(cbz.path, 2, 3, root: root),
        Uint8List.fromList(<int>[30, 40, 50]),
      );
    });

    test('SAF MethodChannel 序列化与随机区间读取', () async {
      const channel = MethodChannel('yomu/external_roots_test');
      final log = <MethodCall>[];
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, (MethodCall call) async {
            log.add(call);
            switch (call.method) {
              case 'pickDirectory':
                return <String, Object?>{
                  'uriOrBookmark': 'content://com.android.externalstorage/tree/primary%3AComics',
                  'displayName': 'Comics',
                  'kind': 'androidSaf',
                  'hasNomedia': false,
                };
              case 'checkPermission':
                return true;
              case 'ensureNomedia':
                return true;
              case 'fileLength':
                return 4096;
              case 'readFileRange':
                return Uint8List.fromList(<int>[0x50, 0x4B, 0x03, 0x04]);
              case 'listTree':
                return <Map<String, Object?>>[
                  <String, Object?>{
                    'uri': 'content://doc/1',
                    'relativePath': 'OnePiece/Vol.1.cbz',
                    'name': 'Vol.1.cbz',
                    'isDirectory': false,
                    'sizeBytes': 4096,
                    'lastModifiedMs': 1700000000000,
                    'isCloudPlaceholder': false,
                  },
                ];
              default:
                return null;
            }
          });
      addTearDown(() {
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(channel, null);
      });

      final bridge = ChannelExternalRootsBridge(channel: channel);
      final picked = await bridge.pickDirectory();
      expect(picked, isNotNull);
      expect(picked!.kind, ExternalRootKind.androidSaf);
      expect(picked.displayName, 'Comics');
      expect(await bridge.checkPermission(picked), isTrue);
      expect(await bridge.ensureNomedia(picked), isTrue);

      final tree = await bridge.listTree(picked);
      expect(tree.single.relativePath, 'OnePiece/Vol.1.cbz');
      expect(await bridge.fileLength('content://doc/1', root: picked), 4096);
      expect(
        await bridge.readFileRange('content://doc/1', 0, 4, root: picked),
        Uint8List.fromList(<int>[0x50, 0x4B, 0x03, 0x04]),
      );
    });

    test('ExternalRootKind 区分本地与远程介质及 .nomedia 能力', () {
      expect(ExternalRootKind.webdav.isRemote, isTrue);
      expect(ExternalRootKind.smb.isRemote, isTrue);
      expect(ExternalRootKind.androidSaf.isRemote, isFalse);
      expect(ExternalRootKind.iosBookmark.isRemote, isFalse);
      expect(ExternalRootKind.localDirectory.isRemote, isFalse);

      expect(ExternalRootKind.webdav.supportsNomedia, isFalse);
      expect(ExternalRootKind.smb.supportsNomedia, isFalse);
      expect(ExternalRootKind.iosBookmark.supportsNomedia, isFalse);
      expect(ExternalRootKind.androidSaf.supportsNomedia, isTrue);
      expect(ExternalRootKind.localDirectory.supportsNomedia, isTrue);

      expect(ExternalRootKind.parse('webdav'), ExternalRootKind.webdav);
      expect(ExternalRootKind.parse('smb'), ExternalRootKind.smb);
      expect(
        ExternalRootKind.parse('unknown_future_kind'),
        ExternalRootKind.localDirectory,
      );
    });

    test(
      'listTree 遇 PlatformException 抛出 ExternalRootException 而非返回空列表',
      () async {
        const channel = MethodChannel('yomu/external_roots_err_test');
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(channel, (MethodCall call) async {
              throw PlatformException(
                code: 'PERMISSION_DENIED',
                message: 'SAF tree permission revoked',
              );
            });
        addTearDown(() {
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
              .setMockMethodCallHandler(channel, null);
        });

        final bridge = ChannelExternalRootsBridge(channel: channel);
        const safRoot = MountedExternalRoot(
          id: 'saf_1',
          displayName: 'SD Card',
          uriOrBookmark: 'content://tree/1',
          kind: ExternalRootKind.androidSaf,
        );
        await expectLater(
          bridge.listTree(safRoot),
          throwsA(
            isA<ExternalRootException>().having(
              (e) => e.kind,
              'kind',
              ExternalRootErrorKind.permissionRevoked,
            ),
          ),
        );

        const webdavRoot = MountedExternalRoot(
          id: 'wd_1',
          displayName: 'NAS',
          uriOrBookmark: 'https://nas.local/comics',
          kind: ExternalRootKind.webdav,
        );
        await expectLater(
          bridge.listTree(webdavRoot),
          throwsA(
            isA<ExternalRootException>().having(
              (e) => e.kind,
              'kind',
              ExternalRootErrorKind.unsupported,
            ),
          ),
        );
        expect(await bridge.ensureNomedia(webdavRoot), isFalse);
      },
    );

    test('listTree 解析新版 {entries, complete} 返回并暴露完整性状态', () async {
      const channel = MethodChannel('yomu/external_roots_status_test');
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, (MethodCall call) async {
            if (call.method != 'listTree') return null;
            return <String, Object?>{
              'entries': <Object?>[
                <String, Object?>{
                  'uri': 'content://tree/1/A/001.jpg',
                  'relativePath': 'A/001.jpg',
                  'name': '001.jpg',
                  'isDirectory': false,
                  'sizeBytes': 10,
                  'lastModifiedMs': 1,
                },
              ],
              'complete': false,
              'unreadableDirs': 2,
              'depthLimited': false,
            };
          });
      addTearDown(() {
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(channel, null);
      });

      final bridge = ChannelExternalRootsBridge(channel: channel);
      const safRoot = MountedExternalRoot(
        id: 'saf_status',
        displayName: 'SD Card',
        uriOrBookmark: 'content://tree/1',
        kind: ExternalRootKind.androidSaf,
      );
      final entries = await bridge.listTree(safRoot);
      expect(entries, hasLength(1));
      expect(entries.single.relativePath, 'A/001.jpg');
      final status = bridge.lastListingStatus(safRoot);
      expect(status.complete, isFalse);
      expect(status.unreadableDirs, 2);
      expect(status.isTruncated, isTrue);
    });

    test('旧版数组返回保持兼容，完整性默认视为完整', () async {
      const channel = MethodChannel('yomu/external_roots_legacy_test');
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, (MethodCall call) async {
            if (call.method != 'listTree') return null;
            return <Object?>[
              <String, Object?>{
                'uri': 'content://tree/1/A/001.jpg',
                'relativePath': 'A/001.jpg',
                'name': '001.jpg',
                'isDirectory': false,
              },
            ];
          });
      addTearDown(() {
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(channel, null);
      });

      final bridge = ChannelExternalRootsBridge(channel: channel);
      const safRoot = MountedExternalRoot(
        id: 'saf_legacy',
        displayName: 'SD Card',
        uriOrBookmark: 'content://tree/1',
        kind: ExternalRootKind.androidSaf,
      );
      expect(await bridge.listTree(safRoot), hasLength(1));
      expect(bridge.lastListingStatus(safRoot).isTruncated, isFalse);
    });
  });
}
