import 'dart:io';

import 'package:drift/drift.dart';
import 'package:yomu/src/data/local/external_roots_dao.dart';
import 'package:yomu/src/data/local/local_catalog_query_dao.dart';
import 'package:yomu/src/data/local/local_comics_storage.dart';
import 'package:yomu/src/data/local/local_storage_kind.dart';
import 'package:yomu/src/data/progress/progress_database.dart';
import 'package:yomu_local_archive/yomu_local_archive.dart';
import 'package:yomu_platform/yomu_platform.dart';

/// 将网盘（WebDAV / SMB）原位挂载的单册漫画流式保存到本机受管沙盒（RM-10）。
///
/// 保存后保留原有 `bookId`、`seriesId`、阅读进度、书签、收藏集与阅读列表引用，
/// 并将该书切换为本机受管存储（断网外出可完整离线阅读，且绝不改动网盘源文件）。
final class RemoteBookOfflineSaver {
  RemoteBookOfflineSaver({
    required ProgressDatabase db,
    required LocalComicsStorage storage,
    required ExternalRootsBridge bridge,
    this.chunkBytes = 256 * 1024,
  }) : _db = db,
       _storage = storage,
       _bridge = bridge;

  final ProgressDatabase _db;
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
    final pages = await _db.localPagesForBook(row.id);
    if (pages.isEmpty) return false;

    final folderRelPath = 'books/$safeFolder/pages';
    final destDir = await _storage.resolveDirectory(folderRelPath);
    await destDir.create(recursive: true);

    var totalBytes = 0;
    final updatedPages = <({int pageNumber, String entryName, int size})>[];
    for (final p in pages) {
      final ext = _imageExtension(p.mediaType, p.entryName);
      final fileName = 'page_${p.pageNumber.toString().padLeft(4, '0')}.$ext';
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
      updatedPages.add((
        pageNumber: p.pageNumber,
        entryName: fileName,
        size: len,
      ));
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
      for (final up in updatedPages) {
        await (_db.update(_db.localPagesRows)..where(
              (t) =>
                  t.bookId.equals(row.id) & t.pageNumber.equals(up.pageNumber),
            ))
            .write(
              LocalPagesRowsCompanion(
                entryName: Value<String>(up.entryName),
                uncompressedSize: Value<int>(up.size),
              ),
            );
      }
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
    final totalLen =
        knownSizeBytes ?? await _bridge.fileLength(remoteUri, root: root);
    final sink = destPart.openWrite();
    var written = 0;
    try {
      while (true) {
        if (totalLen != null && written >= totalLen) break;
        final remaining = totalLen != null ? (totalLen - written) : chunkBytes;
        final toRead = remaining < chunkBytes ? remaining : chunkBytes;
        final chunk = await _bridge.readFileRange(
          remoteUri,
          written,
          toRead,
          root: root,
        );
        if (chunk == null) {
          throw ArchiveException(
            ArchiveErrorKind.ioError,
            'Unable to download remote file: $remoteUri',
          );
        }
        if (chunk.isEmpty) break;
        sink.add(chunk);
        written += chunk.length;
        if (totalLen == null && chunk.length < toRead) break;
      }
      await sink.flush();
      await sink.close();
      if (await destFinal.exists()) await destFinal.delete();
      await destPart.rename(destFinal.path);
      return written;
    } on Object {
      await sink.close();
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
