import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:yomu_platform/yomu_platform.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('RM-06 ChannelSmbBridge', () {
    test(
      '正常序列化 testConnection / listShares / listDirectory / readFileRange',
      () async {
        const channel = MethodChannel('yomu/smb_test_ok');
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(channel, (MethodCall call) async {
              switch (call.method) {
                case 'testConnection':
                  return true;
                case 'listShares':
                  return <Map<String, Object?>>[
                    <String, Object?>{
                      'name': 'Comics',
                      'remark': 'Manga Share',
                    },
                  ];
                case 'listDirectory':
                  return <Map<String, Object?>>[
                    <String, Object?>{
                      'relativePath': 'Frieren/Vol.01.cbz',
                      'name': 'Vol.01.cbz',
                      'isDirectory': false,
                      'sizeBytes': 2048,
                      'lastModifiedMs': 1700000000000,
                    },
                  ];
                case 'fileLength':
                  return 2048;
                case 'readFileRange':
                  return Uint8List.fromList(<int>[0x50, 0x4B, 0x03, 0x04]);
                case 'closeSession':
                  return null;
                default:
                  return null;
              }
            });
        addTearDown(() {
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
              .setMockMethodCallHandler(channel, null);
        });

        final bridge = ChannelSmbBridge(channel: channel);
        const params = SmbConnectionParams(
          rootId: 'smb_1',
          host: '192.168.1.10',
          shareName: 'Comics',
          username: 'reader',
          password: 'pw',
        );

        expect(await bridge.testConnection(params), isTrue);
        final shares = await bridge.listShares(params);
        expect(shares.single.name, 'Comics');
        final entries = await bridge.listDirectory(params, recursive: true);
        expect(entries.single.relativePath, 'Frieren/Vol.01.cbz');
        expect(await bridge.fileLength(params, 'Frieren/Vol.01.cbz'), 2048);
        expect(
          await bridge.readFileRange(params, 'Frieren/Vol.01.cbz', 0, 4),
          Uint8List.fromList(<int>[0x50, 0x4B, 0x03, 0x04]),
        );
        await bridge.closeSession('smb_1');
      },
    );

    test(
      '解析新版 Map{entries, complete, depthLimited} 完整性状态并在 closeSession 时清理',
      () async {
        const channel = MethodChannel('yomu/smb_test_listing_status');
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(channel, (MethodCall call) async {
              if (call.method == 'listDirectory') {
                return <String, Object?>{
                  'entries': <Map<String, Object?>>[
                    <String, Object?>{
                      'relativePath': 'Deep/Vol.01.cbz',
                      'name': 'Vol.01.cbz',
                      'isDirectory': false,
                      'sizeBytes': 1024,
                      'lastModifiedMs': 1700000000000,
                    },
                  ],
                  'complete': false,
                  'unreadableDirs': 0,
                  'depthLimited': true,
                };
              }
              return null;
            });
        addTearDown(() {
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
              .setMockMethodCallHandler(channel, null);
        });

        final bridge = ChannelSmbBridge(channel: channel);
        const params = SmbConnectionParams(
          rootId: 'smb_deep',
          host: '192.168.1.10',
          shareName: 'Comics',
        );
        final entries = await bridge.listDirectory(params, recursive: true);
        expect(entries, hasLength(1));
        final status = bridge.lastListingStatus('smb_deep');
        expect(status.complete, isFalse);
        expect(status.depthLimited, isTrue);
        expect(status.isTruncated, isTrue);

        await bridge.closeSession('smb_deep');
        expect(bridge.lastListingStatus('smb_deep').complete, isTrue);
        expect(bridge.lastListingStatus('smb_deep').depthLimited, isFalse);
      },
    );

    test(
      'parseSmbDirectoryListing 兼容旧数组并在 depthLimited=true 时强制 complete=false',
      () {
        final legacy = parseSmbDirectoryListing(<Map<String, Object?>>[
          <String, Object?>{
            'relativePath': 'A.cbz',
            'name': 'A.cbz',
            'isDirectory': false,
          },
        ]);
        expect(legacy.entries, hasLength(1));
        expect(legacy.status.complete, isTrue);
        expect(legacy.status.isTruncated, isFalse);

        final truncated = parseSmbDirectoryListing(<String, Object?>{
          'entries': const <Object?>[],
          'complete': true,
          'depthLimited': true,
        });
        expect(truncated.status.depthLimited, isTrue);
        expect(truncated.status.complete, isFalse);
        expect(truncated.status.isTruncated, isTrue);
      },
    );

    test('平台错误码正确映射为 ExternalRootException（含 TREE_INCOMPLETE）', () async {
      const channel = MethodChannel('yomu/smb_test_err');
      var errorCode = 'AUTH_FAILED';
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, (MethodCall call) async {
            throw PlatformException(code: errorCode, message: errorCode);
          });
      addTearDown(() {
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(channel, null);
      });

      final bridge = ChannelSmbBridge(channel: channel);
      const params = SmbConnectionParams(
        rootId: 'smb_err',
        host: '192.168.1.10',
        shareName: 'Comics',
      );
      await expectLater(
        bridge.listDirectory(params),
        throwsA(
          isA<ExternalRootException>().having(
            (e) => e.kind,
            'kind',
            ExternalRootErrorKind.authFailed,
          ),
        ),
      );

      errorCode = 'TREE_INCOMPLETE';
      await expectLater(
        bridge.listDirectory(params, recursive: true),
        throwsA(
          isA<ExternalRootException>().having(
            (e) => e.kind,
            'kind',
            ExternalRootErrorKind.treeIncomplete,
          ),
        ),
      );
    });
  });
}
