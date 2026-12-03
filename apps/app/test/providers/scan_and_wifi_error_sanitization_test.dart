import 'dart:io';
import 'dart:typed_data';

import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:yomu/l10n/app_localizations.dart';
import 'package:yomu/l10n/l10n.dart';
import 'package:yomu/src/data/action_result.dart';
import 'package:yomu/src/data/local/local_catalog_database.dart';
import 'package:yomu/src/data/local/local_comic_importer.dart';
import 'package:yomu/src/data/local/local_comics_storage.dart';
import 'package:yomu/src/data/shelf_failure.dart';
import 'package:yomu/src/providers/local_library_center_provider.dart';
import 'package:yomu/src/providers/wifi_transfer_provider.dart';
import 'package:yomu/src/widgets/local_scan_status_banners.dart';
import 'package:yomu_design_system/yomu_design_system.dart';
import 'package:yomu_domain/yomu_domain.dart';
import 'package:yomu_platform/yomu_platform.dart';

void main() {
  group('Structured error states (no raw error.toString() leakage)', () {
    test('scanSingleRoot stores only structured kind on ExternalRootException and generic Exception', () async {
      final tempDir = Directory.systemTemp.createTempSync('yomu_scan_err_');
      final db = LocalCatalogDatabase(NativeDatabase.memory());
      addTearDown(() async {
        await db.close();
        if (tempDir.existsSync()) tempDir.deleteSync(recursive: true);
      });

      final storage = LocalComicsStorage(rootResolver: () async => tempDir);
      final bridge = _ThrowingBridge(
        errorToThrow: const ExternalRootException(
          ExternalRootErrorKind.authFailed,
          '401 Unauthorized for https://alice:topsecret@nas.private.lan/webdav/manga',
        ),
      );
      final scanner = ExternalDirectoryScanner(
        db: db,
        storage: storage,
        bridge: bridge,
      );

      final container = ProviderContainer(
        overrides: <Override>[
          externalDirectoryScannerProvider.overrideWithValue(scanner),
        ],
      );
      addTearDown(container.dispose);

      final controller = container.read(localLibraryScanProvider.notifier);
      const root = MountedExternalRoot(
        id: 'r1',
        displayName: 'NAS Comics',
        uriOrBookmark: 'https://nas.private.lan/webdav/manga',
        kind: ExternalRootKind.webdav,
      );

      await controller.scanSingleRoot(root);
      final remoteErrState = container.read(localLibraryScanProvider);
      expect(remoteErrState.scanning, isFalse);
      expect(remoteErrState.hasError, isTrue);
      expect(remoteErrState.lastErrorKind, ExternalRootErrorKind.authFailed);
      expect(remoteErrState.lastFailure, isNull);

      // Generic exception containing absolute path & SQL fragment.
      bridge.errorToThrow = const FileSystemException(
        'Permission denied at /Users/alice/Private/SELECT * FROM local_books',
        '/Users/alice/Private/manga.cbz',
        OSError('Permission denied', 13),
      );
      await controller.scanSingleRoot(root);
      final fsErrState = container.read(localLibraryScanProvider);
      expect(fsErrState.scanning, isFalse);
      expect(fsErrState.hasError, isTrue);
      expect(fsErrState.lastErrorKind, isNull);
      expect(fsErrState.lastFailure, isA<PermissionDeniedFailure>());
    });

    testWidgets(
      'LocalScanErrorBanner renders localized message without exposing raw URLs or paths',
      (WidgetTester tester) async {
        await tester.pumpWidget(
          MaterialApp(
            locale: const Locale('en'),
            localizationsDelegates: appLocalizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            theme: AppTheme.light(),
            home: Builder(
              builder: (BuildContext context) {
                final l10n = AppLocalizations.of(context);
                return Scaffold(
                  body: Column(
                    children: <Widget>[
                      LocalScanErrorBanner(
                        l10n: l10n,
                        errorKind: ExternalRootErrorKind.authFailed,
                        onDetails: () {},
                      ),
                      LocalScanErrorBanner(
                        l10n: l10n,
                        failure: const DiskFullFailure(),
                        onDetails: () {},
                      ),
                      LocalScanErrorBanner(
                        l10n: l10n,
                        failure: const UnexpectedFailure(''),
                        onDetails: () {},
                      ),
                    ],
                  ),
                );
              },
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(
          find.byKey(const Key('local-center-scan-error')),
          findsNWidgets(3),
        );
        expect(find.textContaining('http://'), findsNothing);
        expect(find.textContaining('SELECT'), findsNothing);
        expect(find.textContaining('/Users/'), findsNothing);
      },
    );

    test(
      'WifiTransferController maps start SocketException to ShelfFailure',
      () async {
        final tempDir = Directory.systemTemp.createTempSync('yomu_wifi_err_');
        final db = LocalCatalogDatabase(NativeDatabase.memory());
        final server = WifiTransferServer(
          importer: LocalComicImporter(
            db: db,
            storage: LocalComicsStorage(rootResolver: () async => tempDir),
            coverEncoder: (
              Uint8List raw, {
              required ReadingDirection direction,
            }) async => raw,
          ),
          lanAddressesResolver: () async => throw const SocketException(
            'Failed to bind 192.168.1.88:8080 at /Users/alice/tmp',
          ),
        );
        addTearDown(() async {
          await server.dispose();
          await db.close();
          if (tempDir.existsSync()) tempDir.deleteSync(recursive: true);
        });

        final container = ProviderContainer(
          overrides: <Override>[
            wifiTransferServerProvider.overrideWithValue(server),
          ],
        );
        addTearDown(container.dispose);

        await container.read(wifiTransferProvider.notifier).start();
        final state = container.read(wifiTransferProvider);
        expect(state.running, isFalse);
        expect(state.starting, isFalse);
        expect(state.error, isA<UnexpectedFailure>());
        expect(server.isRunning, isFalse, reason: '启动后半段失败也必须回收已绑定端口');
      },
    );

    test('start 途中收到 stop 时以 stop 为准，不残留监听或 running 状态', () async {
      final tempDir = Directory.systemTemp.createTempSync('yomu_wifi_race_');
      final db = LocalCatalogDatabase(NativeDatabase.memory());
      final server = WifiTransferServer(
        importer: LocalComicImporter(
          db: db,
          storage: LocalComicsStorage(rootResolver: () async => tempDir),
          coverEncoder: (
            Uint8List raw, {
            required ReadingDirection direction,
          }) async => raw,
        ),
        lanAddressesResolver: () async => const <String>['127.0.0.1'],
      );
      addTearDown(() async {
        await server.dispose();
        await db.close();
        if (tempDir.existsSync()) tempDir.deleteSync(recursive: true);
      });

      final container = ProviderContainer(
        overrides: <Override>[
          wifiTransferServerProvider.overrideWithValue(server),
        ],
      );
      addTearDown(container.dispose);

      final controller = container.read(wifiTransferProvider.notifier);
      final startFuture = controller.start();
      final stopFuture = controller.stop();
      await Future.wait(<Future<void>>[startFuture, stopFuture]);

      final state = container.read(wifiTransferProvider);
      expect(state.running, isFalse);
      expect(state.starting, isFalse);
      expect(state.urls, isEmpty);
      expect(server.isRunning, isFalse);
    });

    test(
      'mapToShelfFailure redacts sensitive strings inside UnexpectedFailure',
      () {
        final failure = mapToShelfFailure(
          Exception(
            'Failed contacting https://admin:pw123@192.168.1.99/dav at /Users/bob/secret.cbz',
          ),
        );
        expect(failure, isA<UnexpectedFailure>());
        final detail = (failure as UnexpectedFailure).detail;
        expect(detail, isNot(contains('pw123')));
        expect(detail, isNot(contains('192.168.1.99')));
        expect(detail, isNot(contains('bob')));
      },
    );
  });
}

final class _ThrowingBridge implements ExternalRootsBridge {
  _ThrowingBridge({required this.errorToThrow});

  Object errorToThrow;

  @override
  Future<bool> checkPermission(MountedExternalRoot root) async => true;

  @override
  Future<bool> ensureNomedia(MountedExternalRoot root) async => false;

  @override
  Future<int?> fileLength(String uri, {MountedExternalRoot? root}) async =>
      null;

  @override
  Future<List<ExternalTreeEntry>> listTree(MountedExternalRoot root) async {
    throw errorToThrow;
  }

  @override
  Future<MountedExternalRoot?> pickDirectory() async => null;

  @override
  Future<Uint8List?> readFileRange(
    String uri,
    int offset,
    int length, {
    MountedExternalRoot? root,
  }) async => null;

  @override
  Future<void> releasePermission(MountedExternalRoot root) async {}

  @override
  Future<bool> triggerCloudDownload(
    String uri, {
    MountedExternalRoot? root,
  }) async => false;
}
