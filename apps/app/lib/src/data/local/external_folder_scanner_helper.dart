import 'dart:typed_data';

import 'package:yomu/src/data/logging/app_logger.dart';
import 'package:yomu/src/data/logging/log_sanitizer.dart';
import 'package:yomu/src/data/local/cover_thumbnail_generator.dart';
import 'package:yomu/src/data/local/external_byte_source.dart';
import 'package:yomu/src/data/local/external_folder_reader.dart';
import 'package:yomu/src/data/local/external_scan_indexer.dart';
import 'package:yomu/src/data/local/local_comic_importer_models.dart';
import 'package:yomu/src/data/local/local_comics_storage.dart';
import 'package:yomu/src/data/local/local_storage_kind.dart';
import 'package:yomu/src/data/local/local_catalog_database.dart';
import 'package:yomu_local_archive/yomu_local_archive.dart';
import 'package:yomu_platform/yomu_platform.dart';

/// 外部挂载目录中识别出的单个散图文件夹漫画候选（RM-09）。
final class ExternalImageFolderCandidate {
  const ExternalImageFolderCandidate({
    required this.dirRelPath,
    required this.folderName,
    required this.parentFolderName,
    required this.images,
    required this.totalBytes,
    required this.maxModifiedMs,
    required this.fingerprintEtag,
    this.comicInfoEntry,
  });

  final String dirRelPath;
  final String folderName;
  final String? parentFolderName;
  final List<ExternalTreeEntry> images;
  final int totalBytes;
  final int maxModifiedMs;
  final String fingerprintEtag;
  final ExternalTreeEntry? comicInfoEntry;
}

/// 从外部目录树中提取纯散图漫画文件夹候选（排除含压缩包/PDF 的目录与纯侧车封面目录）。
List<ExternalImageFolderCandidate> collectExternalImageFolderCandidates(
  List<ExternalTreeEntry> allEntries,
) {
  final archiveDirs = <String>{};
  final imagesByDir = <String, List<ExternalTreeEntry>>{};
  final comicInfoByDir = <String, ExternalTreeEntry>{};

  for (final e in allEntries) {
    if (e.isDirectory || e.isCloudPlaceholder) continue;
    final dirKey = externalParentDirKey(e.relativePath);
    if (isExternalScannableComicFile(e.relativePath)) {
      archiveDirs.add(dirKey);
      continue;
    }
    if (e.name.toLowerCase() == 'comicinfo.xml') {
      comicInfoByDir.putIfAbsent(dirKey, () => e);
      continue;
    }
    if (isSupportedComicImagePath(e.relativePath)) {
      imagesByDir.putIfAbsent(dirKey, () => <ExternalTreeEntry>[]).add(e);
    }
  }

  final candidates = <ExternalImageFolderCandidate>[];
  for (final pair in imagesByDir.entries) {
    final dirKey = pair.key;
    if (dirKey.isEmpty || archiveDirs.contains(dirKey)) continue;
    final imgs = pair.value;
    final hasComicInfo = comicInfoByDir.containsKey(dirKey);
    // 至少 1 张图片才可能成为一本书：只有 ComicInfo.xml、没有图片的目录
    // 曾经会被建成 0 页"加密占位"书，点开只会报错。
    if (imgs.isEmpty) continue;
    // 单张图片 + 无 ComicInfo 视为杂图/侧车封面，不单独成书。
    if (imgs.length < 2 && !hasComicInfo) {
      continue;
    }
    imgs.sort((a, b) => naturalCompare(a.name, b.name));

    var totalBytes = 0;
    var maxMod = 0;
    for (final img in imgs) {
      totalBytes += img.sizeBytes;
      if (img.lastModifiedMs > maxMod) maxMod = img.lastModifiedMs;
    }
    final parts = dirKey.split('/').where((s) => s.isNotEmpty).toList();
    final folderName = parts.last;
    final parentName = parts.length >= 2 ? parts[parts.length - 2] : null;
    candidates.add(
      ExternalImageFolderCandidate(
        dirRelPath: dirKey,
        folderName: folderName,
        parentFolderName: parentName,
        images: List<ExternalTreeEntry>.unmodifiable(imgs),
        totalBytes: totalBytes,
        maxModifiedMs: maxMod,
        fingerprintEtag: 'folder:${imgs.length}:$totalBytes:$maxMod',
        comicInfoEntry: comicInfoByDir[dirKey],
      ),
    );
  }

  candidates.sort((a, b) => naturalCompare(a.dirRelPath, b.dirRelPath));
  return candidates;
}

/// 将外部散图文件夹索引写入本地目录表（仅拉取可选 `ComicInfo.xml` 与封面第 1 页）。
Future<String> indexExternalImageFolder({
  required LocalCatalogDatabase db,
  required LocalComicsStorage storage,
  required ExternalRootsBridge bridge,
  required CoverThumbnailEncoder coverEncoder,
  required String Function(String prefix) nextId,
  required MountedExternalRoot root,
  required ExternalImageFolderCandidate candidate,
  required LocalBooksRow? existing,
  required DateTime? nowOverride,
}) async {
  final bookId = existing?.id ?? nextId('b');
  final safeFolder = bookId.replaceAll(':', '_');

  Uint8List? comicInfoBytes;
  final xmlEntry = candidate.comicInfoEntry;
  if (xmlEntry != null) {
    final xmlLen = xmlEntry.sizeBytes > 0
        ? xmlEntry.sizeBytes
        : await bridge.fileLength(xmlEntry.uri, root: root);
    if (xmlLen != null && xmlLen > 0 && xmlLen <= 2 * 1024 * 1024) {
      comicInfoBytes = await bridge.readFileRange(
        xmlEntry.uri,
        0,
        xmlLen,
        root: root,
      );
    }
  }

  final pages = <ArchivePageEntry>[
    for (var i = 0; i < candidate.images.length; i++)
      ArchivePageEntry(
        number: i + 1,
        entryName: candidate.images[i].uri,
        uncompressedSize: candidate.images[i].sizeBytes,
        mediaType: mediaTypeForPath(candidate.images[i].name),
      ),
  ];

  final reader = ExternalFolderComicReader(
    bridge: bridge,
    root: root,
    pages: pages,
    comicInfoBytes: comicInfoBytes,
  );
  try {
    final kind = root.kind.isRemote
        ? LocalStorageKind.remoteFolder
        : LocalStorageKind.extFolder;
    final committed = await commitComicReaderToDatabase(
      db: db,
      storage: storage,
      coverEncoder: coverEncoder,
      bookId: bookId,
      safeFolder: safeFolder,
      storageKind: kind.wireValue,
      relativePath: candidate.dirRelPath,
      sizeBytes: candidate.totalBytes,
      displayName: candidate.folderName,
      parentFolderName: candidate.parentFolderName,
      reader: reader,
      generateSeriesId: () => nextId('s'),
      seriesIdOverride: existing?.seriesId,
      previousCoverThumbPath: existing?.coverThumbPath,
      mountRootId: root.id,
      sourceRelativePath: candidate.dirRelPath,
      sourceModifiedMs: candidate.maxModifiedMs,
      sourceEtag: candidate.fingerprintEtag,
      nowOverride: nowOverride,
    );
    return committed.seriesId;
  } finally {
    await reader.close();
  }
}

/// 索引单个外部散图文件夹候选并统一归类结果与失败原因（与 [scanExternalArchiveCandidate] 对称）。
Future<
  ({
    String? seriesId,
    ExternalArchiveIndexStatus status,
    ImportFailureReason? reason,
  })
>
scanExternalFolderCandidate({
  required LocalCatalogDatabase db,
  required LocalComicsStorage storage,
  required ExternalRootsBridge bridge,
  required CoverThumbnailEncoder coverEncoder,
  required String Function(String prefix) nextId,
  required MountedExternalRoot root,
  required ExternalImageFolderCandidate candidate,
  required LocalBooksRow? existing,
  required DateTime? nowOverride,
}) async {
  try {
    final seriesId = await indexExternalImageFolder(
      db: db,
      storage: storage,
      bridge: bridge,
      coverEncoder: coverEncoder,
      nextId: nextId,
      root: root,
      candidate: candidate,
      existing: existing,
      nowOverride: nowOverride,
    );
    return (
      seriesId: seriesId,
      status: existing == null
          ? ExternalArchiveIndexStatus.added
          : ExternalArchiveIndexStatus.updated,
      reason: null,
    );
  } on Object catch (error, stack) {
    AppLogger.instance.warning(
      'ExternalDirectoryScanner',
      'folder ${LogSanitizer.redactPath(candidate.dirRelPath)} failed',
      error: error,
      stackTrace: stack,
    );
    return (
      seriesId: null,
      status: ExternalArchiveIndexStatus.failed,
      reason: reasonForScanFailure(error),
    );
  }
}
