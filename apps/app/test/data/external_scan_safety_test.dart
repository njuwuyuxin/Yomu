import 'dart:io';
import 'dart:typed_data';

import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:yomu/src/data/local/external_directory_scanner.dart';
import 'package:yomu/src/data/local/external_roots_dao.dart';
import 'package:yomu/src/data/local/local_catalog_write_dao.dart';
import 'package:yomu/src/data/local/local_comics_storage.dart';
import 'package:yomu/src/data/local/local_catalog_database.dart';
import 'package:yomu_local_archive/yomu_local_archive.dart';
import 'package:yomu_platform/yomu_platform.dart';

/// 目录枚举不完整 / 挂载失效时，扫描**绝不能**把已有书当成"被删除"清掉。
void main() {
  late Directory tempDir;
  late LocalCatalogDatabase db;
  late LocalComicsStorage storage;
  late MountedExternalRoot root;

  setUp(() async {
    tempDir = Directory.systemTemp.createTempSync('yomu_scan_safe_');
    db = LocalCatalogDatabase(NativeDatabase.memory());
    storage = LocalComicsStorage(rootResolver: () async => tempDir);
    root = const MountedExternalRoot(
      id: 'root_safe',
      displayName: 'Giant',
      uriOrBookmark: 'content://tree/giant',
      kind: ExternalRootKind.androidSaf,
    );
    await db.upsertMountedRoot(root);
    await db.insertImportedLocalBook(
      LocalBookImportDraft(
        bookId: 'b_existing',
        seriesTitle: 'Series',
        bookName: 'Vol 1',
        storageKind: 'saf_zip',
        relativePath: 'content://tree/giant/A/Vol1.cbz',
        sizeBytes: 4096,
        pages: const <ArchivePageEntry>[],
        mountRootId: root.id,
        sourceRelativePath: 'A/Vol1.cbz',
      ),
      generateSeriesId: () => 's_existing',
    );
  });

  tearDown(() async {
    await db.close();
    if (tempDir.existsSync()) tempDir.deleteSync(recursive: true);
  });

  test('枚举不完整（部分子目录读不到）：不清理任何书，并在统计里标记 incomplete', () async {
    final bridge = _ListingBridge(
      entries: <ExternalTreeEntry>[
        const ExternalTreeEntry(
          uri: 'content://tree/giant/readme.txt',
          relativePath: 'readme.txt',
          name: 'readme.txt',
          isDirectory: false,
        ),
      ],
      status: const ExternalTreeListingStatus(
        complete: false,
        unreadableDirs: 1,
      ),
    );
    final scanner = ExternalDirectoryScanner(
      db: db,
      storage: storage,
      bridge: bridge,
      coverEncoder: (Uint8List raw, {required direction}) async => raw,
    );

    final summary = await scanner.scanRoot(root);

    expect(summary.incomplete, isTrue);
    expect(summary.removed, 0);
    expect(await db.booksForMountedRoot(root.id), hasLength(1));
  });

  test('枚举返回空但授权已失效：抛 permissionRevoked 且保留全部索引', () async {
    final bridge = _ListingBridge(
      entries: const <ExternalTreeEntry>[],
      permission: false,
    );
    final scanner = ExternalDirectoryScanner(
      db: db,
      storage: storage,
      bridge: bridge,
      coverEncoder: (Uint8List raw, {required direction}) async => raw,
    );

    await expectLater(
      scanner.scanRoot(root),
      throwsA(
        isA<ExternalRootException>().having(
          (ExternalRootException e) => e.kind,
          'kind',
          ExternalRootErrorKind.permissionRevoked,
        ),
      ),
    );
    expect(await db.booksForMountedRoot(root.id), hasLength(1));
  });

  test('枚举返回空但枚举被标记为不完整：抛 treeIncomplete 且保留索引', () async {
    final bridge = _ListingBridge(
      entries: const <ExternalTreeEntry>[],
      status: const ExternalTreeListingStatus(complete: false),
    );
    final scanner = ExternalDirectoryScanner(
      db: db,
      storage: storage,
      bridge: bridge,
      coverEncoder: (Uint8List raw, {required direction}) async => raw,
    );

    await expectLater(
      scanner.scanRoot(root),
      throwsA(
        isA<ExternalRootException>().having(
          (ExternalRootException e) => e.kind,
          'kind',
          ExternalRootErrorKind.treeIncomplete,
        ),
      ),
    );
    expect(await db.booksForMountedRoot(root.id), hasLength(1));
  });
}

final class _ListingBridge extends ChannelExternalRootsBridge {
  _ListingBridge({
    required this.entries,
    this.status = const ExternalTreeListingStatus(),
    this.permission = true,
  });

  final List<ExternalTreeEntry> entries;
  final ExternalTreeListingStatus status;
  final bool permission;

  @override
  Future<List<ExternalTreeEntry>> listTree(MountedExternalRoot root) async =>
      entries;

  @override
  ExternalTreeListingStatus lastListingStatus(MountedExternalRoot root) =>
      status;

  @override
  Future<bool> checkPermission(MountedExternalRoot root) async => permission;
}
