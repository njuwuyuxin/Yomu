import 'dart:io';
import 'dart:typed_data';

import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:yomu/src/data/local/comic_reader_factory.dart';
import 'package:yomu/src/data/local/external_folder_scanner_helper.dart';
import 'package:yomu/src/data/local/external_roots_dao.dart';
import 'package:yomu/src/data/local/local_catalog_query_dao.dart';
import 'package:yomu/src/data/local/local_catalog_write_dao.dart';
import 'package:yomu/src/data/local/local_comic_importer_models.dart';
import 'package:yomu/src/data/local/local_comics_storage.dart';
import 'package:yomu/src/data/local/local_reader_repository.dart';
import 'package:yomu/src/data/local/local_catalog_database.dart';
import 'package:yomu/src/data/shelf_failure.dart';
import 'package:yomu_local_archive/yomu_local_archive.dart';
import 'package:yomu_platform/yomu_platform.dart';

/// 失败原因必须**准确**：JPG 打不开不能再提示"已加密"，授权失效不能提示"已删除"。
void main() {
  group('ArchiveErrorKind → ShelfFailure 准确映射', () {
    test('损坏 / 格式不支持 / 无图片页 各有各的失败类型，绝不伪装成加密', () {
      final corrupted = shelfFailureFromArchive(
        const ArchiveException(ArchiveErrorKind.corruptedArchive),
      );
      expect(corrupted, isA<CorruptFileFailure>());
      expect(corrupted, isNot(isA<EncryptedArchiveFailure>()));

      final unsupported = shelfFailureFromArchive(
        const ArchiveException(ArchiveErrorKind.unsupportedContainer),
      );
      expect(unsupported, isA<UnsupportedFormatFailure>());

      final noImages = shelfFailureFromArchive(
        const ArchiveException(ArchiveErrorKind.noImages),
      );
      expect(noImages, isA<NoImagesFailure>());

      final empty = shelfFailureFromArchive(
        const ArchiveException(ArchiveErrorKind.emptyFile),
      );
      expect(empty, isA<EmptyFileFailure>());

      final textOnly = shelfFailureFromArchive(
        const ArchiveException(ArchiveErrorKind.textOnlyEpub),
      );
      expect(textOnly, isA<TextOnlyBookFailure>());
    });

    test('真正加密才返回 EncryptedArchiveFailure；加密 PDF 单独一类', () {
      expect(
        shelfFailureFromArchive(
          const ArchiveException(ArchiveErrorKind.encryptedArchive),
        ),
        isA<EncryptedArchiveFailure>(),
      );
      expect(
        shelfFailureFromArchive(
          const ArchiveException(ArchiveErrorKind.encryptedPdfUnsupported),
        ),
        isA<EncryptedPdfUnsupportedFailure>(),
      );
    });

    test('ioError 按上下文区分"文件没了"与"挂载掉线"', () {
      expect(
        shelfFailureFromArchive(
          const ArchiveException(ArchiveErrorKind.ioError),
        ),
        isA<FileMissingFailure>(),
      );
      expect(
        shelfFailureFromArchive(
          const ArchiveException(ArchiveErrorKind.ioError),
          ioFailure: const MountUnavailableFailure(),
        ),
        isA<MountUnavailableFailure>(),
      );
      expect(
        shelfFailureFromArchive(
          const ArchiveException(ArchiveErrorKind.permissionDenied),
        ),
        isA<PermissionDeniedFailure>(),
      );
      expect(
        shelfFailureFromArchive(
          const ArchiveException(ArchiveErrorKind.pageOutOfRange),
        ),
        isA<PageOutOfRangeFailure>(),
      );
    });
  });

  group('ImportFailureReason 准确映射', () {
    test('加密 PDF 不再折叠成普通加密，页码错乱归入损坏', () {
      expect(
        mapArchiveImportFailure(ArchiveErrorKind.encryptedPdfUnsupported),
        ImportFailureReason.encryptedPdfUnsupported,
      );
      expect(
        mapArchiveImportFailure(ArchiveErrorKind.encryptedArchive),
        ImportFailureReason.encrypted,
      );
      expect(
        mapArchiveImportFailure(ArchiveErrorKind.pageOutOfRange),
        ImportFailureReason.corrupted,
      );
      expect(
        mapArchiveImportFailure(ArchiveErrorKind.fileMissing),
        ImportFailureReason.fileMissing,
      );
      expect(
        mapArchiveImportFailure(ArchiveErrorKind.permissionDenied),
        ImportFailureReason.permissionDenied,
      );
      expect(
        mapArchiveImportFailure(ArchiveErrorKind.cloudPlaceholderDownloading),
        ImportFailureReason.cloudPlaceholder,
      );
    });

    test('挂载异常按授权 / 断网 / 路径丢失分开', () {
      expect(
        mapExternalRootImportFailure(
          const ExternalRootException(ExternalRootErrorKind.permissionRevoked),
        ),
        ImportFailureReason.permissionDenied,
      );
      expect(
        mapExternalRootImportFailure(
          const ExternalRootException(ExternalRootErrorKind.authFailed),
        ),
        ImportFailureReason.mountAuthFailed,
      );
      expect(
        mapExternalRootImportFailure(
          const ExternalRootException(ExternalRootErrorKind.networkUnreachable),
        ),
        ImportFailureReason.mountUnreachable,
      );
      expect(
        mapExternalRootImportFailure(
          const ExternalRootException(ExternalRootErrorKind.notFound),
        ),
        ImportFailureReason.fileMissing,
      );
    });

    test('扫描期任意异常都能落到具体原因，而不是只剩一个计数', () {
      expect(
        reasonForScanFailure(
          const ArchiveException(ArchiveErrorKind.corruptedArchive),
        ),
        ImportFailureReason.corrupted,
      );
      expect(
        reasonForScanFailure(
          const FileSystemException('no space', '/x', OSError('', 28)),
        ),
        ImportFailureReason.diskFull,
      );
      expect(
        reasonForScanFailure(
          const FileSystemException('denied', '/x', OSError('', 13)),
        ),
        ImportFailureReason.permissionDenied,
      );
    });
  });

  group('散图文件夹索引与打开', () {
    test('只有 ComicInfo.xml、没有任何图片的目录不再被索引成 0 页书', () {
      final candidates = collectExternalImageFolderCandidates(
        <ExternalTreeEntry>[
          const ExternalTreeEntry(
            uri: '/ext/OnlyXml/ComicInfo.xml',
            relativePath: 'OnlyXml/ComicInfo.xml',
            name: 'ComicInfo.xml',
            isDirectory: false,
            sizeBytes: 64,
          ),
        ],
      );
      expect(candidates, isEmpty);
    });

    test('挂载根缺失时打开 content:// 散图文件夹：明确报"挂载已失效"，绝不报加密', () async {
      final tempDir = Directory.systemTemp.createTempSync('yomu_err_');
      addTearDown(() => tempDir.deleteSync(recursive: true));
      final db = LocalCatalogDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      final storage = LocalComicsStorage(rootResolver: () async => tempDir);

      await db.insertImportedLocalBook(
        const LocalBookImportDraft(
          bookId: 'b_orphan_folder',
          seriesTitle: 'Orphan',
          bookName: 'Ch 1',
          storageKind: 'ext_folder',
          relativePath: 'Orphan/Ch1',
          sizeBytes: 10,
          pages: <ArchivePageEntry>[
            ArchivePageEntry(
              number: 1,
              entryName: 'content://tree/Orphan/Ch1/001.jpg',
              uncompressedSize: 10,
            ),
          ],
          mountRootId: 'root_removed',
          sourceRelativePath: 'Orphan/Ch1',
        ),
        generateSeriesId: () => 's_orphan',
      );

      final factory = ComicReaderFactory(db: db, storage: storage);
      await expectLater(
        factory.open(
          (await db.localBookRowById('b_orphan_folder'))!,
          entries: const <ArchivePageEntry>[
            ArchivePageEntry(
              number: 1,
              entryName: 'content://tree/Orphan/Ch1/001.jpg',
              uncompressedSize: 10,
            ),
          ],
        ),
        throwsA(
          isA<ArchiveException>().having(
            (ArchiveException e) => e.kind,
            'kind',
            ArchiveErrorKind.mountUnavailable,
          ),
        ),
      );

      final repo = LocalReaderRepository(
        db,
        storage,
        externalRoots: ChannelExternalRootsBridge(),
      );
      addTearDown(repo.dispose);
      await expectLater(
        repo.pageImage('b_orphan_folder', 1),
        throwsA(isA<MountUnavailableFailure>()),
      );
      await expectLater(
        repo.pageImage('b_orphan_folder', 1),
        throwsA(isNot(isA<EncryptedArchiveFailure>())),
      );
    });

    test('本地目录挂载用"挂载根 + 相对目录"拼绝对路径，不再退化到 CWD 相对路径', () async {
      final tempDir = Directory.systemTemp.createTempSync('yomu_err_local_');
      addTearDown(() => tempDir.deleteSync(recursive: true));
      final extRoot = Directory('${tempDir.path}/ext')..createSync();
      final bookDir = Directory('${extRoot.path}/Series/Vol 1')
        ..createSync(recursive: true);
      File('${bookDir.path}/001.png')
          .writeAsBytesSync(Uint8List.fromList(<int>[1, 2, 3]));

      final db = LocalCatalogDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      final storage = LocalComicsStorage(rootResolver: () async => tempDir);
      final realRoot = MountedExternalRoot(
        id: 'root_local',
        displayName: 'Local',
        uriOrBookmark: extRoot.path,
        kind: ExternalRootKind.localDirectory,
      );
      await db.upsertMountedRoot(realRoot);
      await db.insertImportedLocalBook(
        const LocalBookImportDraft(
          bookId: 'b_local_folder',
          seriesTitle: 'Series',
          bookName: 'Vol 1',
          storageKind: 'ext_folder',
          relativePath: 'Series/Vol 1',
          sizeBytes: 3,
          pages: <ArchivePageEntry>[],
          mountRootId: 'root_local',
          sourceRelativePath: 'Series/Vol 1',
        ),
        generateSeriesId: () => 's_local',
      );

      final repo = LocalReaderRepository(
        db,
        storage,
        externalRoots: ChannelExternalRootsBridge(),
      );
      addTearDown(repo.dispose);
      // 0 页占位：打开时重新扫描绝对目录，得到 1 页而不是"内容不存在"。
      expect(await repo.pages('b_local_folder'), hasLength(1));
      expect(await repo.pageImage('b_local_folder', 1), <int>[1, 2, 3]);
    });
  });
}
