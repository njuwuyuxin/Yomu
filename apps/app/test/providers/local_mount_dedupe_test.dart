import 'dart:async';
import 'dart:io';

import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_test/flutter_test.dart';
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

/// 按序返回预设挂载根（模拟系统目录选择器每次都给新 id）。
final class _SequencedPickBridge extends ChannelExternalRootsBridge {
  _SequencedPickBridge(this.roots);

  final List<MountedExternalRoot> roots;
  int picks = 0;

  @override
  Future<MountedExternalRoot?> pickDirectory() async {
    if (picks >= roots.length) return null;
    return roots[picks++];
  }
}

MountedExternalRoot _root({
  required String id,
  required String uri,
  ExternalRootKind kind = ExternalRootKind.localDirectory,
  String displayName = 'SD Manga',
}) => MountedExternalRoot(
  id: id,
  displayName: displayName,
  uriOrBookmark: uri,
  kind: kind,
  hasNomedia: true,
);

void main() {
  late Directory sandboxDir;
  late Directory externalDir;
  late LocalCatalogDatabase db;
  late ProviderContainer container;
  late _SequencedPickBridge bridge;

  setUp(() {
    sandboxDir = Directory.systemTemp.createTempSync('yomu_mount_dedupe_');
    externalDir = Directory.systemTemp.createTempSync('yomu_mount_dedupe_ext_');
    db = LocalCatalogDatabase(NativeDatabase.memory());
    final storage = LocalComicsStorage(rootResolver: () async => sandboxDir);
    bridge = _SequencedPickBridge(<MountedExternalRoot>[
      _root(id: 'root_pick_1', uri: externalDir.path),
      // 系统目录选择器每次都会给新 id——重复挂载同一目录不应新增挂载根。
      _root(id: 'root_pick_2', uri: externalDir.path),
    ]);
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
        externalRootsBridgeProvider.overrideWithValue(bridge),
        externalDirectoryScannerProvider.overrideWithValue(
          ExternalDirectoryScanner(db: db, storage: storage, bridge: bridge),
        ),
      ],
    );
  });

  tearDown(() async {
    container.dispose();
    await db.close();
    if (sandboxDir.existsSync()) sandboxDir.deleteSync(recursive: true);
    if (externalDir.existsSync()) externalDir.deleteSync(recursive: true);
  });

  Future<MountedRootSummary?> latestSummary() async {
    final completer = Completer<List<MountedRootSummary>>();
    final subscription = container.listen(mountedRootsProvider, (_, next) {
      final value = next.value;
      if (value != null && !completer.isCompleted) completer.complete(value);
    });
    addTearDown(subscription.close);
    final current = container.read(mountedRootsProvider).value;
    if (current != null && !completer.isCompleted) completer.complete(current);
    final summaries = await completer.future.timeout(
      const Duration(seconds: 5),
    );
    return summaries.isEmpty ? null : summaries.first;
  }

  Future<void> insertBook(String rootId) => db.insertImportedLocalBook(
    LocalBookImportDraft(
      bookId: 'local:book_$rootId',
      seriesTitle: 'External Manga',
      bookName: 'Vol.1',
      storageKind: 'saf_zip',
      relativePath: '${externalDir.path}/Vol.1.cbz',
      sizeBytes: 1024,
      pages: const <ArchivePageEntry>[],
      mountRootId: rootId,
      sourceRelativePath: 'Vol.1.cbz',
    ),
    generateSeriesId: () => 'local:series_$rootId',
  );

  test('重复挂载同一外部目录只保留第一个挂载根并只显示一行', () async {
    final controller = container.read(localLibraryScanProvider.notifier);

    await controller.mountExternalDirectory();
    await controller.mountExternalDirectory();

    final roots = await db.allMountedRoots();
    expect(roots, hasLength(1));
    expect(roots.single.id, 'root_pick_1');

    final summary = await latestSummary();
    expect(summary?.id, 'root_pick_1');
  });

  test('历史重复挂载行在挂载时收敛，重复行的索引一并清理', () async {
    await db.upsertMountedRoot(
      _root(id: 'root_legacy', uri: externalDir.path),
      nowOverride: DateTime.utc(2026, 11, 20),
    );
    await db.upsertMountedRoot(
      _root(id: 'root_legacy_dup', uri: externalDir.path),
      nowOverride: DateTime.utc(2026, 12, 1),
    );
    await insertBook('root_legacy_dup');

    await container
        .read(localLibraryScanProvider.notifier)
        .mountExternalDirectory();

    final roots = await db.allMountedRoots();
    expect(roots, hasLength(1));
    expect(roots.single.id, 'root_legacy');
    expect(await db.booksForMountedRoot('root_legacy_dup'), isEmpty);
  });

  test('历史重复挂载行只展示一次，卸载一次就把全部重复行清掉', () async {
    await db.upsertMountedRoot(
      _root(id: 'root_legacy', uri: externalDir.path),
      nowOverride: DateTime.utc(2026, 11, 20),
    );
    await db.upsertMountedRoot(
      _root(id: 'root_legacy_dup', uri: externalDir.path),
      nowOverride: DateTime.utc(2026, 12, 1),
    );
    await insertBook('root_legacy_dup');

    final summary = await latestSummary();
    expect(summary?.id, 'root_legacy');

    await container
        .read(localLibraryScanProvider.notifier)
        .unmountRoot(summary!);

    expect(await db.allMountedRoots(), isEmpty);
    expect(await db.booksForMountedRoot('root_legacy_dup'), isEmpty);
  });

  test('同一外部引用但协议不同时视为两个独立挂载根', () async {
    await db.upsertMountedRoot(_root(id: 'root_folder', uri: externalDir.path));
    await db.upsertMountedRoot(
      _root(
        id: 'root_bookmark',
        uri: externalDir.path,
        kind: ExternalRootKind.iosBookmark,
      ),
    );

    final summary = await latestSummary();
    expect(summary, isNotNull);
    expect(await db.allMountedRoots(), hasLength(2));
  });
}
