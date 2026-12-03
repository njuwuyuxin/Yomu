import 'dart:io';

import 'package:drift/drift.dart';
import 'package:yomu/src/data/local/external_roots_dao.dart';
import 'package:yomu/src/data/local/local_catalog_query_dao.dart';
import 'package:yomu/src/data/local/local_comics_storage.dart';
import 'package:yomu/src/data/local/local_storage_kind.dart';
import 'package:yomu/src/data/local/tall_pdf_upgrade.dart';
import 'package:yomu/src/data/local/local_catalog_database.dart';
import 'package:yomu_local_archive/yomu_local_archive.dart';
import 'package:yomu_platform/yomu_platform.dart';

/// 将网盘（WebDAV / SMB）原位挂载的单册漫画流式保存到本机受管沙盒（RM-10）。
///
/// 保存后保留原有 `bookId`、`seriesId`、阅读进度、书签、收藏集与阅读列表引用，
/// 并将该书切换为本机受管存储（断网外出可完整离线阅读，且绝不改动网盘源文件）。
final class RemoteBookOfflineSaver {
  RemoteBookOfflineSaver({
    required LocalCatalogDatabase db,
    required LocalComicsStorage storage,
    required ExternalRootsBridge bridge,
    this.chunkBytes = 256 * 1024,
  }) : _db = db,
       _storage = storage,
       _bridge = bridge;

  final LocalCatalogDatabase _db;
  final LocalComicsStorage _storage;
  final ExternalRootsBridge _bridge;
  final int chunkBytes;

  /// 执行离线保存；若书籍原本已是本机受管书则返回 `false`。
  Future<bool> saveBookToLocalSandbox(String bookId) async {
    final row = await _db.localBookRowById(bookId);
    if (row == null) return false;
    final kind = LocalStorageKind.parse(row.storageKind);
    if (!kind.isRemote || row.mountRootId == null) return false;

    final rootRow = await _db.mountedRootById(row.mountRootId!);
    if (rootRow == null) return false;
    final root = mountedRootFromRow(rootRow);
    final safeFolder = bookId.replaceAll(':', '_');

    if (kind == LocalStorageKind.remoteFolder) {
      return _saveRemoteFolderBook(row, root, safeFolder);
    }
    return _saveRemoteSingleFileBook(row, root, kind, safeFolder);
  }

  Future<bool> _saveRemoteSingleFileBook(
    LocalBooksRow row,
    MountedExternalRoot root,
    LocalStorageKind kind,
    String safeFolder,
  ) async {
    final managedKind = _managedKindOf(kind);
    final ext = _extensionFor(kind, row.sourceRelativePath ?? row.relativePath);
    final destRelPath = 'books/$safeFolder/comic.$ext';
    final destFile = await _storage.resolveFile(destRelPath);
    await destFile.parent.create(recursive: true);

    final partFile = File('${destFile.path}.part');
    final writtenBytes = await _streamRemoteToFile(
      remoteUri: row.relativePath,
      root: root,
      destPart: partFile,
      destFinal: destFile,
      knownSizeBytes: row.sizeBytes > 0 ? row.sizeBytes : null,
    );

    await (_db.update(
      _db.localBooksRows,
    )..where((t) => t.id.equals(row.id))).write(
      LocalBooksRowsCompanion(
        storageKind: Value<String>(managedKind.wireValue),
        relativePath: Value<String>(destRelPath),
        sizeBytes: Value<int>(writtenBytes),
        mountRootId: const Value<String?>(null),
        sourceRelativePath: const Value<String?>(null),
        sourceModifiedMs: const Value<int?>(null),
        sourceEtag: const Value<String?>(null),
      ),
    );
    return true;
  }

  Future<bool> _saveRemoteFolderBook(
    LocalBooksRow row,
    MountedExternalRoot root,
    String safeFolder,
  ) async {
    final pages = localPageRowsToArchiveEntries(
      await _db.localPagesForBook(row.id),
    );
    if (pages.isEmpty) return false;

    final folderRelPath = 'books/$safeFolder/pages';
    final destDir = await _storage.resolveDirectory(folderRelPath);
    await destDir.create(recursive: true);

    var totalBytes = 0;
    try {
      for (final p in pages) {
        final ext = _imageExtension(p.mediaType, p.entryName);
        final fileName = 'page_${p.number.toString().padLeft(4, '0')}.$ext';
        final destFile = File('${destDir.path}/$fileName');
        final partFile = File('${destFile.path}.part');
        final len = await _streamRemoteToFile(
          remoteUri: p.entryName,
          root: root,
          destPart: partFile,
          destFinal: destFile,
          knownSizeBytes: p.uncompressedSize > 0 ? p.uncompressedSize : null,
        );
        totalBytes += len;
      }
    } on Object {
      if (await destDir.exists()) {
        try {
          await destDir.delete(recursive: true);
        } on FileSystemException {
          // 忽略失败后的残留目录清理异常。
        }
      }
      rethrow;
    }

    await _db.transaction(() async {
      await (_db.update(
        _db.localBooksRows,
      )..where((t) => t.id.equals(row.id))).write(
        LocalBooksRowsCompanion(
          storageKind: Value<String>(LocalStorageKind.folder.wireValue),
          relativePath: Value<String>(folderRelPath),
          sizeBytes: Value<int>(totalBytes),
          mountRootId: const Value<String?>(null),
          sourceRelativePath: const Value<String?>(null),
          sourceModifiedMs: const Value<int?>(null),
          sourceEtag: const Value<String?>(null),
        ),
      );
      // 转为本机受管文件夹后按需枚举即可，清除原远程散图 URI 页表节省数据库空间。
      await (_db.delete(
        _db.localPagesRows,
      )..where((t) => t.bookId.equals(row.id))).go();
    });
    return true;
  }

  Future<int> _streamRemoteToFile({
    required String remoteUri,
    required MountedExternalRoot root,
    required File destPart,
    required File destFinal,
    required int? knownSizeBytes,
  }) async {
    final totalLen = (knownSizeBytes != null && knownSizeBytes > 0)
        ? knownSizeBytes
        : await _bridge.fileLength(remoteUri, root: root);
    if (totalLen == null || totalLen <= 0) {
      throw ArchiveException(
        ArchiveErrorKind.ioError,
        'Unable to determine remote file length: $remoteUri',
      );
    }

    final sink = destPart.openWrite();
    var sinkClosed = false;
    var written = 0;
    try {
      while (written < totalLen) {
        final remaining = totalLen - written;
        final toRead = remaining < chunkBytes ? remaining : chunkBytes;
        final chunk = await _bridge.readFileRange(
          remoteUri,
          written,
          toRead,
          root: root,
        );
        if (chunk == null || chunk.isEmpty) {
          throw ArchiveException(
            ArchiveErrorKind.ioError,
            'Incomplete remote download ($written/$totalLen bytes): $remoteUri',
          );
        }
        if (written + chunk.length > totalLen) {
          throw ArchiveException(
            ArchiveErrorKind.ioError,
            'Remote download exceeded expected length ($totalLen bytes): $remoteUri',
          );
        }
        sink.add(chunk);
        written += chunk.length;
      }
      await sink.flush();
      await sink.close();
      sinkClosed = true;

      final partLength = await destPart.length();
      if (partLength != totalLen) {
        throw ArchiveException(
          ArchiveErrorKind.ioError,
          'Downloaded file size mismatch ($partLength != $totalLen): $remoteUri',
        );
      }
      if (await destFinal.exists()) await destFinal.delete();
      await destPart.rename(destFinal.path);
      return written;
    } on Object {
      if (!sinkClosed) {
        await sink.close();
      }
      if (await destPart.exists()) {
        try {
          await destPart.delete();
        } on FileSystemException {
          // 忽略残留临时文件清理失败。
        }
      }
      rethrow;
    }
  }
}

LocalStorageKind _managedKindOf(LocalStorageKind remoteKind) =>
    switch (remoteKind) {
      LocalStorageKind.remoteEpub => LocalStorageKind.epub,
      LocalStorageKind.remoteMobi => LocalStorageKind.mobi,
      LocalStorageKind.remoteTar => LocalStorageKind.tar,
      LocalStorageKind.remotePdf => LocalStorageKind.pdf,
      LocalStorageKind.remoteCb7 => LocalStorageKind.cb7,
      LocalStorageKind.remoteCbr => LocalStorageKind.cbr,
      LocalStorageKind.remoteFolder => LocalStorageKind.folder,
      _ => LocalStorageKind.zip,
    };

String _extensionFor(LocalStorageKind kind, String rawPath) {
  final clean = rawPath.split('?').first;
  final dot = clean.lastIndexOf('.');
  if (dot >= 0 && dot + 1 < clean.length) {
    final ext = clean
        .substring(dot + 1)
        .replaceAll(RegExp(r'[^a-zA-Z0-9]'), '');
    if (ext.isNotEmpty && ext.length <= 6) return ext.toLowerCase();
  }
  return switch (kind) {
    LocalStorageKind.remoteEpub => 'epub',
    LocalStorageKind.remoteMobi => 'mobi',
    LocalStorageKind.remoteTar => 'cbt',
    LocalStorageKind.remotePdf => 'pdf',
    LocalStorageKind.remoteCb7 => 'cb7',
    LocalStorageKind.remoteCbr => 'cbr',
    _ => 'cbz',
  };
}

String _imageExtension(String? mediaType, String rawUri) {
  if (mediaType != null) {
    if (mediaType.contains('png')) return 'png';
    if (mediaType.contains('webp')) return 'webp';
    if (mediaType.contains('gif')) return 'gif';
    if (mediaType.contains('avif')) return 'avif';
  }
  final ext = _extensionFor(LocalStorageKind.remoteZip, rawUri);
  return ext == 'cbz' ? 'jpg' : ext;
}
