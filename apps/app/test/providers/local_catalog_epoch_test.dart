import 'dart:io';

import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_test/flutter_test.dart';
import 'package:yomu/src/data/local/local_catalog_query_dao.dart';
import 'package:yomu/src/data/local/local_catalog_write_dao.dart';
import 'package:yomu/src/data/local/local_comics_storage.dart';
import 'package:yomu/src/data/local/local_library_repository.dart';
import 'package:yomu/src/data/local/mounted_root_summary.dart';
import 'package:yomu/src/data/local/local_catalog_database.dart';
import 'package:yomu/src/data/progress/progress_database.dart';
import 'package:yomu/src/data/remote_mount/mount_credential_store.dart';
import 'package:yomu/src/providers/external_roots_providers.dart';
import 'package:yomu/src/providers/library_providers.dart';
import 'package:yomu/src/data/local/external_roots_dao.dart';
import 'package:yomu/src/providers/local_library_center_provider.dart';
import 'package:yomu/src/providers/progress_providers.dart';
import 'package:yomu/src/providers/search_providers.dart';
import 'package:yomu/src/providers/shelf_controller.dart';
import 'package:yomu/src/providers/source_registry_provider.dart';
import 'package:yomu_local_archive/yomu_local_archive.dart';
import 'package:yomu_platform/yomu_platform.dart';

/// 测试用书架控制器：只提供 `refreshForSource` 的空实现，避免拉起真实设置/服务器存储。
final class _NoopShelfController extends ShelfController {
  @override
  ShelfState build() => const ShelfState();

  @override
  Future<void> refreshForSource(String sourceKey) async {}
}

void main() {
  late Directory sandboxDir;
  late LocalCatalogDatabase db;
  late ProviderContainer container;

  setUp(() {
    sandboxDir = Directory.systemTemp.createTempSync('yomu_catalog_epoch_');
    db = LocalCatalogDatabase(NativeDatabase.memory());
    final storage = LocalComicsStorage(rootResolver: () async => sandboxDir);
    container = ProviderContainer(
      overrides: <Override>[
        localCatalogDatabaseProvider.overrideWithValue(db),
        progressDatabaseProvider.overrideWith((Ref ref) {
          final pDb = ProgressDatabase(NativeDatabase.memory());
          ref.onDispose(pDb.close);
          return pDb;
        }),
        localComicsStorageProvider.overrideWithValue(storage),
        localLibraryRepositoryProvider.overrideWithValue(
          LocalLibraryRepository(db, storage),
        ),
        libraryRepositoryProvider.overrideWith(
          (Ref ref) => ref.watch(localLibraryRepositoryProvider),
        ),
        shelfProvider.overrideWith(_NoopShelfController.new),
        mountCredentialStoreProvider.overrideWithValue(
          MountCredentialStore.inMemory(),
        ),
        externalRootsBridgeProvider.overrideWithValue(
          ChannelExternalRootsBridge(),
        ),
      ],
    );
  });

  tearDown(() async {
    container.dispose();
    await db.close();
    if (sandboxDir.existsSync()) sandboxDir.deleteSync(recursive: true);
  });

  test('卸载挂载根后本机编目纪元自增，搜索不再返回已删除的系列与书', () async {
    const root = MountedExternalRoot(
      id: 'root_epoch',
      displayName: 'External',
      uriOrBookmark: '/external',
      kind: ExternalRootKind.localDirectory,
    );
    await db.upsertMountedRoot(root);
    await db.insertImportedLocalBook(
      const LocalBookImportDraft(
        bookId: 'local:b_epoch',
        seriesTitle: 'Epoch Manga',
        bookName: 'Vol.1',
        storageKind: 'saf_zip',
        relativePath: '/external/Vol.1.cbz',
        sizeBytes: 1024,
        pages: <ArchivePageEntry>[],
        mountRootId: 'root_epoch',
        sourceRelativePath: 'Vol.1.cbz',
      ),
      generateSeriesId: () => 'local:s_epoch',
    );

    const SearchQuery query = (query: 'Epoch', readStatus: null, tag: null);
    expect(
      (await container.read(searchSeriesProvider(query).future)).items,
      hasLength(1),
    );
    expect(
      (await container.read(searchBooksProvider(query).future)).items,
      hasLength(1),
    );
    expect(container.read(localCatalogEpochProvider), 0);

    await container
        .read(localLibraryScanProvider.notifier)
        .unmountRoot(
          MountedRootSummary(
            id: root.id,
            displayName: root.displayName,
            uriOrBookmark: root.uriOrBookmark,
            kind: root.kind,
            enabled: true,
            hasNomedia: false,
            booksCount: 1,
            createdAt: DateTime.utc(2026, 12, 1),
          ),
        );

    expect(
      container.read(localCatalogEpochProvider),
      1,
      reason: '卸载后必须递增纪元，搜索 provider 才会重新查库',
    );
    expect(
      (await container.read(searchSeriesProvider(query).future)).items,
      isEmpty,
    );
    expect(
      (await container.read(searchBooksProvider(query).future)).items,
      isEmpty,
    );
    expect((await db.queryLocalSeries()).items, isEmpty);
    expect(await db.booksForMountedRoot(root.id), isEmpty);
  });
}
