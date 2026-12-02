import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:yomu/src/data/local/cover_thumbnail_generator.dart';
import 'package:yomu/src/data/local/local_catalog_edit_dao.dart';
import 'package:yomu/src/data/local/local_catalog_write_dao.dart';
import 'package:yomu/src/data/local/local_comics_storage.dart';
import 'package:yomu/src/data/local/local_import_cleanup.dart';
import 'package:yomu/src/data/local/local_page_index_policy.dart';
import 'package:yomu/src/data/local/local_storage_kind.dart';
import 'package:yomu/src/data/local/native_pdf_reader.dart';
import 'package:yomu/src/data/local/local_catalog_database.dart';
import 'package:yomu_domain/yomu_domain.dart';
import 'package:yomu_local_archive/yomu_local_archive.dart';
import 'package:yomu_platform/yomu_platform.dart';

export 'package:yomu/src/data/local/local_import_cleanup.dart'
    show ImportCancellationToken, ImportCancelledException;

/// 单本导入失败的结构化原因（UI 按枚举展示本地化提示）。
///
/// 每个值都必须能被准确说清；不允许再出现"任何失败 → 不支持或已加密"
/// （JPG / 授权失效 / 磁盘满都会因此被误报成加密）。
enum ImportFailureReason {
  emptyFile,
  unsupportedFormat,
  encrypted,
  encryptedPdfUnsupported,
  corrupted,
  noImages,
  textOnlyEpub,
  fileMissing,
  permissionDenied,
  mountAuthFailed,
  mountUnreachable,
  cloudPlaceholder,
  diskFull,
  incomplete,
  cancelled,
  ioError,
  unknown,
}

final class ImportFailureItem {
  const ImportFailureItem({required this.fileName, required this.reason});

  final String fileName;
  final ImportFailureReason reason;
}

final class LocalImportBatchResult {
  const LocalImportBatchResult({
    this.importedSeriesIds = const <String>[],
    this.importedBookIds = const <String>[],
    this.failures = const <ImportFailureItem>[],
    this.cancelled = false,
  });

  final List<String> importedSeriesIds;
  final List<String> importedBookIds;
  final List<ImportFailureItem> failures;
  final bool cancelled;

  int get importedCount => importedBookIds.length;
  bool get hasFailures => failures.isNotEmpty;
}

typedef ImportProgressCallback = void Function(
  int completed,
  int total,
  String currentName,
);

ImportFailureReason mapArchiveImportFailure(ArchiveErrorKind kind) =>
    switch (kind) {
      ArchiveErrorKind.emptyFile => ImportFailureReason.emptyFile,
      ArchiveErrorKind.unsupportedContainer ||
      ArchiveErrorKind.unsupportedCompression =>
        ImportFailureReason.unsupportedFormat,
      ArchiveErrorKind.encryptedArchive => ImportFailureReason.encrypted,
      ArchiveErrorKind.encryptedPdfUnsupported =>
        ImportFailureReason.encryptedPdfUnsupported,
      ArchiveErrorKind.corruptedArchive => ImportFailureReason.corrupted,
      ArchiveErrorKind.noImages => ImportFailureReason.noImages,
      ArchiveErrorKind.textOnlyEpub => ImportFailureReason.textOnlyEpub,
      ArchiveErrorKind.fileMissing => ImportFailureReason.fileMissing,
      ArchiveErrorKind.permissionDenied => ImportFailureReason.permissionDenied,
      ArchiveErrorKind.mountUnavailable => ImportFailureReason.mountUnreachable,
      ArchiveErrorKind.cloudPlaceholderDownloading =>
        ImportFailureReason.cloudPlaceholder,
      ArchiveErrorKind.pageOutOfRange => ImportFailureReason.corrupted,
      ArchiveErrorKind.ioError => ImportFailureReason.ioError,
    };

/// `dart:io` 文件系统异常 → 导入失败原因（磁盘满 / 文件没了 / 无权限要分开说）。
ImportFailureReason mapFileSystemImportFailure(FileSystemException error) =>
    switch (error.osError?.errorCode) {
      28 || 112 => ImportFailureReason.diskFull,
      2 || 3 => ImportFailureReason.fileMissing,
      5 || 13 => ImportFailureReason.permissionDenied,
      _ => ImportFailureReason.ioError,
    };

/// 扫描/导入过程中的任意异常 → 可展示的失败原因。
///
/// 以前这里把原因整个丢掉、只留一个 `failed` 计数，横幅只能写"检查目录权限"；
/// 现在至少能告诉用户到底是损坏、加密、授权失效还是断网。
ImportFailureReason reasonForScanFailure(Object error) => switch (error) {
  ArchiveException(:final kind) => mapArchiveImportFailure(kind),
  ExternalRootException() => mapExternalRootImportFailure(error),
  FileSystemException() => mapFileSystemImportFailure(error),
  TimeoutException() => ImportFailureReason.incomplete,
  _ => ImportFailureReason.unknown,
};

/// 挂载层异常 → 导入失败原因（区分"授权失效 / 断网 / 路径没了"）。
ImportFailureReason mapExternalRootImportFailure(ExternalRootException error) =>
    switch (error.kind) {
      ExternalRootErrorKind.authFailed => ImportFailureReason.mountAuthFailed,
      ExternalRootErrorKind.certificateUntrusted ||
      ExternalRootErrorKind.networkUnreachable =>
        ImportFailureReason.mountUnreachable,
      ExternalRootErrorKind.notFound => ImportFailureReason.fileMissing,
      ExternalRootErrorKind.permissionRevoked =>
        ImportFailureReason.permissionDenied,
      ExternalRootErrorKind.cancelled => ImportFailureReason.cancelled,
      ExternalRootErrorKind.unsupported =>
        ImportFailureReason.unsupportedFormat,
      ExternalRootErrorKind.treeIncomplete => ImportFailureReason.incomplete,
      ExternalRootErrorKind.ioError => ImportFailureReason.ioError,
    };

/// 从已打开的 [ComicArchiveReader] 提取元数据与封面缩略图，并事务写入本地目录表。
Future<({String seriesId, String bookId})> commitComicReaderToDatabase({
  required LocalCatalogDatabase db,
  required LocalComicsStorage storage,
  required CoverThumbnailEncoder coverEncoder,
  required String bookId,
  required String safeFolder,
  required String storageKind,
  required String relativePath,
  required int sizeBytes,
  required String displayName,
  required String? parentFolderName,
  required ComicArchiveReader reader,
  required String Function() generateSeriesId,
  String? seriesIdOverride,
  String? previousCoverThumbPath,
  String? mountRootId,
  String? sourceRelativePath,
  int? sourceModifiedMs,
  String? sourceEtag,
  DateTime? nowOverride,
}) async {
  final xmlBytes = reader.comicInfoBytes;
  final meta = xmlBytes != null
      ? parseComicInfoXml(xmlBytes)
      : (reader.embeddedMetadata ?? const ComicInfoMetadata());
  final inferred = inferTitlesFromFileName(
    displayName,
    parentFolderName: parentFolderName,
    embeddedTitle: meta.title,
  );

  final seriesTitle = _nonEmpty(meta.series) ?? inferred.seriesTitle;
  final bookName = _nonEmpty(meta.title) ?? inferred.bookTitle;
  final number =
      _nonEmpty(meta.number) ??
      (meta.volume != null ? '${meta.volume}' : inferred.number);
  final numberSort = double.tryParse(number) ?? inferred.numberSort;

  // 0 页容器（如只有 ComicInfo.xml 的空目录）没有可提取的封面；
  // 这里必须显式跳过，否则 clamp(1, 0) 会抛 ArgumentError 让整次扫描崩掉。
  final coverPageNumber = reader.pages.isEmpty
      ? null
      : meta.frontCoverPageIndex != null
      ? (meta.frontCoverPageIndex! + 1).clamp(1, reader.pages.length)
      : 1;
  String? coverRelPath;
  try {
    if (coverPageNumber != null) {
      final rawCover =
          await reader.readCoverImage() ??
          (reader is NativePdfComicReader
              ? await reader.renderAtWidth(
                  coverPageNumber,
                  targetWidthPx: NativePdfComicReader.defaultThumbnailWidthPx,
                )
              : await reader.readPage(coverPageNumber));
      final encoded = await coverEncoder(
        rawCover,
        direction: meta.readingDirection,
      );
      if (encoded != null && encoded.isNotEmpty) {
        final ext = coverFileExtensionForBytes(encoded);
        coverRelPath = 'covers/$safeFolder.$ext';
        final coverFile = await storage.resolveFile(coverRelPath);
        await coverFile.parent.create(recursive: true);
        await coverFile.writeAsBytes(encoded, flush: true);
        if (previousCoverThumbPath != null &&
            previousCoverThumbPath.isNotEmpty &&
            previousCoverThumbPath != coverRelPath) {
          await _tryDeleteOldCover(storage, previousCoverThumbPath);
        }
      }
    }
  } on Exception {
    coverRelPath = null;
  }

  final parsedKind = LocalStorageKind.parse(storageKind);
  final persistedPages = shouldPersistLocalPages(reader, parsedKind)
      ? (reader is NativePdfComicReader
            ? reader.pages
            : compactPagesForStorage(reader.pages))
      : const <ArchivePageEntry>[];

  return db.insertImportedLocalBook(
    LocalBookImportDraft(
      bookId: bookId,
      seriesIdOverride: seriesIdOverride,
      seriesTitle: seriesTitle,
      bookName: bookName,
      number: number,
      numberSort: numberSort,
      summary: meta.summary ?? '',
      publisher: meta.publisher ?? '',
      authors: meta.authors,
      tags: meta.tags,
      readingDirection: meta.readingDirection,
      releaseDate: meta.releaseDate,
      storageKind: storageKind,
      relativePath: relativePath,
      sizeBytes: sizeBytes,
      coverThumbPath: coverRelPath,
      pages: persistedPages,
      pagesCount: reader.pages.length,
      chapters: reader.chapters,
      mountRootId: mountRootId,
      sourceRelativePath: sourceRelativePath,
      sourceModifiedMs: sourceModifiedMs,
      sourceEtag: sourceEtag,
    ),
    generateSeriesId: generateSeriesId,
    nowOverride: nowOverride,
  );
}

/// 将目录侧车封面图（`cover.*` / `folder.*` / `poster.*`）编码落盘并绑定为本地系列封面。
///
/// 未找到目标系列，或系列已锁定/已有自定义封面且 [overwriteExisting] 为 `false` 时返回 `null`。
Future<String?> applySidecarSeriesCover({
  required LocalCatalogDatabase db,
  required LocalComicsStorage storage,
  required CoverThumbnailEncoder coverEncoder,
  required Uint8List imageBytes,
  String? seriesId,
  String? seriesTitle,
  bool overwriteExisting = false,
}) async {
  if (imageBytes.isEmpty) return null;
  final target = await db.findLocalSeriesForSidecarCover(
    seriesId: seriesId,
    seriesTitle: seriesTitle,
    overwriteExisting: overwriteExisting,
  );
  if (target == null) return null;

  final direction = ReadingDirection.values.firstWhere(
    (d) => d.name == target.readingDirection,
    orElse: () => ReadingDirection.unknown,
  );
  Uint8List? encoded;
  try {
    encoded = await coverEncoder(imageBytes, direction: direction);
  } on Exception {
    encoded = null;
  }
  final payload = (encoded != null && encoded.isNotEmpty)
      ? encoded
      : imageBytes;
  final safeSeries = target.id.replaceAll(':', '_');
  final ext = coverFileExtensionForBytes(payload);
  final relPath = 'covers/series_$safeSeries.$ext';
  final coverFile = await storage.resolveFile(relPath);
  await coverFile.parent.create(recursive: true);
  await coverFile.writeAsBytes(payload, flush: true);
  final prevCustom = target.customCoverPath;
  await db.setLocalSeriesCustomCoverPath(
    seriesId: target.id,
    coverRelativePath: relPath,
  );
  if (prevCustom != null && prevCustom.isNotEmpty && prevCustom != relPath) {
    await _tryDeleteOldCover(storage, prevCustom);
  }
  return target.id;
}

Future<void> _tryDeleteOldCover(
  LocalComicsStorage storage,
  String relPath,
) async {
  try {
    final oldFile = await storage.resolveFile(relPath);
    if (await oldFile.exists()) await oldFile.delete();
  } on FileSystemException {
    // 旧格式封面清理失败不阻断入库。
  }
}

String? _nonEmpty(String? s) =>
    (s == null || s.trim().isEmpty) ? null : s.trim();

Future<void> writeStreamToFile(
  Stream<List<int>> stream,
  File dest, {
  ImportCancellationToken? cancelToken,
}) async {
  cancelToken?.throwIfCancelled();
  final sink = dest.openWrite();
  try {
    // 不用 stream.pipe(sink)：PlatformFile.readAsByteStream() 的运行时类型是
    // Stream<Uint8List>，而 IOSink 实现的是 StreamConsumer<List<int>>，
    // Dart 泛型协变检查会在 Stream<Uint8List>.pipe 上抛 TypeError。
    await for (final chunk in stream) {
      cancelToken?.throwIfCancelled();
      sink.add(chunk);
    }
    await sink.flush();
  } finally {
    await sink.close();
  }
}

String importBaseName(String path) {
  final norm = path.replaceAll(r'\', '/');
  final stripped = norm.endsWith('/')
      ? norm.substring(0, norm.length - 1)
      : norm;
  final idx = stripped.lastIndexOf('/');
  return idx < 0 ? stripped : stripped.substring(idx + 1);
}
