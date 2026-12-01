import 'dart:typed_data';

import 'package:yomu_local_archive/yomu_local_archive.dart';
import 'package:yomu_platform/yomu_platform.dart';

/// 面向外部挂载目录（本地 SAF/iOS/普通目录 及 WebDAV/SMB 远程目录）的散图文件夹原位读取器（RM-09）。
///
/// 每页的 `ArchivePageEntry.entryName` 保存目标页图的外部 URI（如 `https://...`、`smb://...`、
/// `content://...` 或本地路径），翻页时按需通过 [ExternalRootsBridge.readFileRange] 拉取单页，零全目录拷贝。
final class ExternalFolderComicReader implements ComicArchiveReader {
  ExternalFolderComicReader({
    required ExternalRootsBridge bridge,
    required MountedExternalRoot? root,
    required List<ArchivePageEntry> pages,
    Uint8List? comicInfoBytes,
    List<ArchiveChapter> chapters = const <ArchiveChapter>[],
  }) : _bridge = bridge,
       _root = root,
       pages = List<ArchivePageEntry>.unmodifiable(pages),
       comicInfoBytes = comicInfoBytes,
       chapters = List<ArchiveChapter>.unmodifiable(chapters);

  static const int _maxSingleImageBytes = 64 * 1024 * 1024;
  static const int _chunkBytes = 256 * 1024;

  final ExternalRootsBridge _bridge;
  final MountedExternalRoot? _root;

  @override
  final List<ArchivePageEntry> pages;

  @override
  final Uint8List? comicInfoBytes;

  @override
  ComicInfoMetadata? get embeddedMetadata => null;

  @override
  final List<ArchiveChapter> chapters;

  @override
  Future<Uint8List> readPage(int pageNumber) async {
    if (pageNumber < 1 || pageNumber > pages.length) {
      throw ArchiveException(
        ArchiveErrorKind.pageOutOfRange,
        'Page $pageNumber out of 1..${pages.length}',
      );
    }
    final entry = pages[pageNumber - 1];
    final uri = entry.entryName;
    final knownLen = entry.uncompressedSize > 0
        ? entry.uncompressedSize
        : await _bridge.fileLength(uri, root: _root);
    if (knownLen != null && knownLen > _maxSingleImageBytes) {
      throw ArchiveException(
        ArchiveErrorKind.corruptedArchive,
        'Remote image exceeds limit: $uri',
      );
    }
    if (knownLen != null && knownLen > 0) {
      final bytes = await _bridge.readFileRange(uri, 0, knownLen, root: _root);
      if (bytes == null || bytes.isEmpty) {
        throw ArchiveException(
          ArchiveErrorKind.ioError,
          'Unable to read external image page: $uri',
        );
      }
      return bytes;
    }

    // 未知长度时按 256 KiB 分块流式拉取直到 EOF。
    final builder = BytesBuilder(copy: false);
    var offset = 0;
    while (offset < _maxSingleImageBytes) {
      final chunk = await _bridge.readFileRange(
        uri,
        offset,
        _chunkBytes,
        root: _root,
      );
      if (chunk == null) {
        throw ArchiveException(
          ArchiveErrorKind.ioError,
          'Unable to read external image page: $uri',
        );
      }
      if (chunk.isEmpty) break;
      builder.add(chunk);
      offset += chunk.length;
      if (chunk.length < _chunkBytes) break;
    }
    final bytes = builder.takeBytes();
    if (bytes.isEmpty) {
      throw ArchiveException(
        ArchiveErrorKind.emptyFile,
        'Empty external image page: $uri',
      );
    }
    return bytes;
  }

  @override
  Future<Uint8List?> readCoverImage() async => null;

  @override
  Future<void> close() async {}
}
