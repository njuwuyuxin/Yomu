import 'dart:io';
import 'dart:typed_data';

import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:yomu/src/data/local/archive_password_store.dart';
import 'package:yomu/src/data/local/external_directory_scanner.dart';
import 'package:yomu/src/data/local/external_roots_dao.dart';
import 'package:yomu/src/data/local/local_catalog_query_dao.dart';
import 'package:yomu/src/data/local/local_comics_storage.dart';
import 'package:yomu/src/data/local/local_reader_repository.dart';
import 'package:yomu/src/data/local/local_catalog_database.dart';
import 'package:yomu/src/data/shelf_failure.dart';
import 'package:yomu_domain/yomu_domain.dart';
import 'package:yomu_platform/yomu_platform.dart';

Uint8List _fakePng(int width, int height) {
  final b = ByteData(32)
    ..setUint32(16, width)
    ..setUint32(20, height);
  final bytes = b.buffer.asUint8List();
  bytes.setRange(0, 8, const <int>[
    0x89,
    0x50,
    0x4E,
    0x47,
    0x0D,
    0x0A,
    0x1A,
    0x0A,
  ]);
  bytes.setRange(12, 16, const <int>[0x49, 0x48, 0x44, 0x52]);
  return bytes;
}

void main() {
  group('外部挂载目录加密 PDF/归档静默解锁、同目录密码复用与锁定占位建索引', () {
    late Directory sandboxDir;
    late LocalCatalogDatabase db;
    late ArchivePasswordStore passwordStore;

    setUp(() {
      sandboxDir = Directory.systemTemp.createTempSync('yomu_enc_scan_sb_');
      db = LocalCatalogDatabase(NativeDatabase.memory());
      passwordStore = ArchivePasswordStore.inMemory();
    });

    tearDown(() async {
      await db.close();
      if (sandboxDir.existsSync()) sandboxDir.deleteSync(recursive: true);
    });

    test('按文件名密码提示与同目录已解锁密码自动静默解锁全套加密 PDF 并记忆单书密码', () async {
      const entries = <ExternalTreeEntry>[
        ExternalTreeEntry(
          uri: 'content://tree/ys/37.pdf',
          relativePath: '野兽2/37密码0913.pdf',
          name: '37密码0913.pdf',
          sizeBytes: 1000,
          lastModifiedMs: 100,
          isDirectory: false,
        ),
        ExternalTreeEntry(
          uri: 'content://tree/ys/48.pdf',
          relativePath: '野兽2/野兽48：5455.pdf',
          name: '野兽48：5455.pdf',
          sizeBytes: 1001,
          lastModifiedMs: 101,
          isDirectory: false,
        ),
        ExternalTreeEntry(
          uri: 'content://tree/ys/52.pdf',
          relativePath: '野兽2/野兽52（6491）.pdf',
          name: '野兽52（6491）.pdf',
          sizeBytes: 1002,
          lastModifiedMs: 102,
          isDirectory: false,
        ),
        // 同目录无密码提示文件，与 52 共用 6491
        ExternalTreeEntry(
          uri: 'content://tree/ys/54.pdf',
          relativePath: '野兽2/野兽54.pdf',
          name: '野兽54.pdf',
          sizeBytes: 1003,
          lastModifiedMs: 103,
          isDirectory: false,
        ),
        ExternalTreeEntry(
          uri: 'content://tree/ys/sp01.pdf',
          relativePath: '野兽都该死 外传特刊/特刊 01：6491.pdf',
          name: '特刊 01：6491.pdf',
          sizeBytes: 1004,
          lastModifiedMs: 104,
          isDirectory: false,
        ),
        ExternalTreeEntry(
          uri: 'content://tree/ys/sp02.pdf',
          relativePath: '野兽都该死 外传特刊/特刊 02.pdf',
          name: '特刊 02.pdf',
          sizeBytes: 1005,
          lastModifiedMs: 105,
          isDirectory: false,
        ),
      ];

      final pdfBridge = _PasswordAwarePdfBridge(<String, String>{
        'content://tree/ys/37.pdf': '0913',
        'content://tree/ys/48.pdf': '5455',
        'content://tree/ys/52.pdf': '6491',
        'content://tree/ys/54.pdf': '6491',
        'content://tree/ys/sp01.pdf': '6491',
        'content://tree/ys/sp02.pdf': '6491',
      });
      final scanner = ExternalDirectoryScanner(
        db: db,
        storage: LocalComicsStorage(rootResolver: () async => sandboxDir),
        bridge: _StaticTreeBridge(entries),
        pdfBridge: pdfBridge,
        passwordStore: passwordStore,
        coverEncoder: (
          Uint8List raw, {
          required ReadingDirection direction,
        }) async => raw,
      );
      const root = MountedExternalRoot(
        id: 'root_ys',
        displayName: '野兽都该死',
        uriOrBookmark: 'content://tree/ys',
        kind: ExternalRootKind.androidSaf,
      );
      await db.upsertMountedRoot(root);

      final summary = await scanner.scanRoot(root);
      expect(summary.added, 6);
      expect(summary.failed, 0);

      final books = await db.booksForMountedRoot(root.id);
      expect(books, hasLength(6));
      for (final b in books) {
        expect(b.pagesCount, 3, reason: '${b.sourceRelativePath} 应完成解锁并写入页数');
        expect(b.coverThumbPath, isNotNull);
        expect(await passwordStore.getBookPassword(b.id), isNotNull);
      }

      // 二次增量复扫：全部零开销跳过
      final second = await scanner.scanRoot(root);
      expect(second.added, 0);
      expect(second.updated, 0);
      expect(second.skipped, 6);
      expect(second.failed, 0);
    });

    test('未知密码的加密 PDF 保留为 0 页惰性索引而不丢失；后续补录词典复扫或阅读器解锁后自动回填页表', () async {
      const entries = <ExternalTreeEntry>[
        ExternalTreeEntry(
          uri: 'content://tree/sec/secret.pdf',
          relativePath: 'SecretSeries/secret.pdf',
          name: 'secret.pdf',
          sizeBytes: 2048,
          lastModifiedMs: 200,
          isDirectory: false,
        ),
        ExternalTreeEntry(
          uri: 'content://tree/sec/secret2.pdf',
          relativePath: 'SecretSeries/secret2.pdf',
          name: 'secret2.pdf',
          sizeBytes: 2049,
          lastModifiedMs: 201,
          isDirectory: false,
        ),
      ];
      final pdfBridge = _PasswordAwarePdfBridge(<String, String>{
        'content://tree/sec/secret.pdf': 'alpha99',
        'content://tree/sec/secret2.pdf': 'beta88',
      });
      final storage = LocalComicsStorage(rootResolver: () async => sandboxDir);
      final bridge = _StaticTreeBridge(entries);
      final scanner = ExternalDirectoryScanner(
        db: db,
        storage: storage,
        bridge: bridge,
        pdfBridge: pdfBridge,
        passwordStore: passwordStore,
        coverEncoder: (
          Uint8List raw, {
          required ReadingDirection direction,
        }) async => raw,
      );
      const root = MountedExternalRoot(
        id: 'root_sec',
        displayName: 'Secrets',
        uriOrBookmark: 'content://tree/sec',
        kind: ExternalRootKind.androidSaf,
      );
      await db.upsertMountedRoot(root);

      // 1) 首次扫描无密码：两本书均入库占位，不报 failed，不从书架消失
      final first = await scanner.scanRoot(root);
      expect(first.added, 2);
      expect(first.failed, 0);
      final afterFirst = await db.booksForMountedRoot(root.id);
      expect(afterFirst, hasLength(2));
      expect(afterFirst.every((b) => b.pagesCount == 0), isTrue);

      // 2) 未补密码直接复扫：仍保持 skipped，不误报 updated
      final second = await scanner.scanRoot(root);
      expect(second.added, 0);
      expect(second.updated, 0);
      expect(second.skipped, 2);
      expect(second.failed, 0);

      // 3) 在阅读器中打开 secret.pdf：未解锁前抛 EncryptedArchiveFailure；保存密码后立刻解锁并回填页表
      final book1 = afterFirst.firstWhere(
        (b) => b.sourceRelativePath == 'SecretSeries/secret.pdf',
      );
      final readerRepo = LocalReaderRepository(
        db,
        storage,
        externalRoots: bridge,
        pdfBridge: pdfBridge,
        passwordStore: passwordStore,
      );
      addTearDown(readerRepo.dispose);

      await expectLater(
        readerRepo.pages(book1.id),
        throwsA(isA<EncryptedArchiveFailure>()),
      );

      // 输错密码时返回 false，且绝不写入单书存储或常用密码词典
      final wrongOk = await readerRepo.unlockWithPassword(
        book1.id,
        'wrong_pwd',
        saveToDictionary: true,
      );
      expect(wrongOk, isFalse);
      expect(await passwordStore.getBookPassword(book1.id), isNull);
      expect(await passwordStore.loadCommonPasswords(), isEmpty);

      // 输入正确密码校验通过后写入单书存储（并按选项写入词典）并回填页表
      final rightOk = await readerRepo.unlockWithPassword(
        book1.id,
        'alpha99',
        saveToDictionary: true,
      );
      expect(rightOk, isTrue);
      expect(await passwordStore.getBookPassword(book1.id), 'alpha99');
      expect(await passwordStore.loadCommonPasswords(), <String>['alpha99']);
      final unlockedPages = await readerRepo.pages(book1.id);
      expect(unlockedPages, hasLength(3));
      expect((await db.localBookRowById(book1.id))?.pagesCount, 3);
      // 普通 PDF 无需持久化逐页索引，打开时按需读取页表以节省机内数据库空间。
      expect(await db.localPagesForBook(book1.id), isEmpty);

      // 4) 将 beta88 加入常用密码词典后复扫：secret2.pdf 自动解锁并补齐页表与封面
      await passwordStore.addCommonPassword('beta88');
      final third = await scanner.scanRoot(root);
      expect(third.updated, 1);
      expect(third.skipped, 1);
      expect(third.failed, 0);

      final book2 = (await db.booksForMountedRoot(
        root.id,
      )).firstWhere((b) => b.sourceRelativePath == 'SecretSeries/secret2.pdf');
      expect(book2.pagesCount, 3);
      expect(book2.coverThumbPath, isNotNull);
    });

    test('Android 14 及以下返回 passwordUnsupported 时仍保留占位索引且阅读器抛 EncryptedPdfUnsupportedFailure', () async {
      const entries = <ExternalTreeEntry>[
        ExternalTreeEntry(
          uri: 'content://tree/legacy/enc.pdf',
          relativePath: 'Legacy/enc.pdf',
          name: 'enc.pdf',
          sizeBytes: 1024,
          lastModifiedMs: 300,
          isDirectory: false,
        ),
      ];
      final legacyPdfBridge = _UnsupportedEncryptedPdfBridge();
      final storage = LocalComicsStorage(rootResolver: () async => sandboxDir);
      final bridge = _StaticTreeBridge(entries);
      final scanner = ExternalDirectoryScanner(
        db: db,
        storage: storage,
        bridge: bridge,
        pdfBridge: legacyPdfBridge,
        passwordStore: passwordStore,
      );
      const root = MountedExternalRoot(
        id: 'root_legacy',
        displayName: 'Legacy',
        uriOrBookmark: 'content://tree/legacy',
        kind: ExternalRootKind.androidSaf,
      );
      await db.upsertMountedRoot(root);

      final summary = await scanner.scanRoot(root);
      expect(summary.added, 1);
      expect(summary.failed, 0);
      expect(legacyPdfBridge.inspectCalls, 1);

      final book = (await db.booksForMountedRoot(root.id)).single;
      final readerRepo = LocalReaderRepository(
        db,
        storage,
        externalRoots: bridge,
        pdfBridge: legacyPdfBridge,
        passwordStore: passwordStore,
      );
      addTearDown(readerRepo.dispose);

      await expectLater(
        readerRepo.pages(book.id),
        throwsA(isA<EncryptedPdfUnsupportedFailure>()),
      );
    });
  });
}

final class _StaticTreeBridge extends ChannelExternalRootsBridge {
  _StaticTreeBridge(this.entries);

  final List<ExternalTreeEntry> entries;

  @override
  Future<List<ExternalTreeEntry>> listTree(MountedExternalRoot root) async =>
      entries;
}

final class _PasswordAwarePdfBridge implements NativePdfBridge {
  _PasswordAwarePdfBridge(this.requiredPasswords);

  final Map<String, String> requiredPasswords;

  void _check(String filePath, String? password) {
    final expected = requiredPasswords[filePath];
    if (expected != null && password != expected) {
      throw const PdfPlatformException(
        PdfOpenErrorKind.invalidPassword,
        'Password required to access document',
      );
    }
  }

  @override
  Future<PdfDocumentInfo> inspect(String filePath, {String? password}) async {
    _check(filePath, password);
    return const PdfDocumentInfo(
      pageCount: 3,
      pages: <PdfPageMetrics>[
        PdfPageMetrics(pageNumber: 1, widthPt: 600, heightPt: 900),
        PdfPageMetrics(pageNumber: 2, widthPt: 600, heightPt: 900),
        PdfPageMetrics(pageNumber: 3, widthPt: 600, heightPt: 900),
      ],
    );
  }

  @override
  Future<Uint8List> renderPage({
    required String filePath,
    required int pageNumber,
    required int targetWidthPx,
    double? clipTopFraction,
    double? clipBottomFraction,
    String? password,
  }) async {
    _check(filePath, password);
    return _fakePng(480, 720);
  }

  @override
  Future<void> closeDocument(String filePath) async {}
}

final class _UnsupportedEncryptedPdfBridge implements NativePdfBridge {
  int inspectCalls = 0;

  @override
  Future<PdfDocumentInfo> inspect(String filePath, {String? password}) async {
    inspectCalls++;
    throw const PdfPlatformException(
      PdfOpenErrorKind.passwordUnsupported,
      'Encrypted PDF requires Android 15+',
    );
  }

  @override
  Future<Uint8List> renderPage({
    required String filePath,
    required int pageNumber,
    required int targetWidthPx,
    double? clipTopFraction,
    double? clipBottomFraction,
    String? password,
  }) async {
    throw const PdfPlatformException(
      PdfOpenErrorKind.passwordUnsupported,
      'Encrypted PDF requires Android 15+',
    );
  }

  @override
  Future<void> closeDocument(String filePath) async {}
}
