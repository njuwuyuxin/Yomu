import 'dart:io';
import 'dart:typed_data';

import 'package:yomu_platform/yomu_platform.dart';

/// 外部目录导入的底层流式读取助手（从 `local_external_directory_import.dart` 拆出，
/// 让导入编排与字节搬运各自保持在单文件规模红线内）。

const int externalCopyChunkBytes = 256 * 1024;
const int maxExternalSidecarBytes = 20 * 1024 * 1024;

/// 以 256 KiB 分块流式读取外部挂载条目，避免整文件进内存。
Stream<List<int>> openExternalFileStream({
  required ExternalRootsBridge bridge,
  required MountedExternalRoot root,
  required ExternalTreeEntry entry,
}) async* {
  final knownLen = entry.sizeBytes > 0
      ? entry.sizeBytes
      : await bridge.fileLength(entry.uri, root: root);
  var offset = 0;
  while (true) {
    final remaining = knownLen != null
        ? knownLen - offset
        : externalCopyChunkBytes;
    if (knownLen != null && remaining <= 0) break;
    final toRead = remaining < externalCopyChunkBytes
        ? remaining
        : externalCopyChunkBytes;
    final chunk = await bridge.readFileRange(
      entry.uri,
      offset,
      toRead,
      root: root,
    );
    if (chunk == null) {
      throw FileSystemException(
        'Failed to read external file range',
        entry.uri,
      );
    }
    if (chunk.isEmpty) break;
    yield chunk;
    offset += chunk.length;
    if (knownLen == null && chunk.length < toRead) break;
  }
}

/// 读取小体积侧车文件（`ComicInfo.xml` / 封面）；读不到或超限返回 `null`。
Future<Uint8List?> readExternalSmallBytes({
  required ExternalRootsBridge bridge,
  required MountedExternalRoot root,
  required ExternalTreeEntry entry,
  int maxBytes = maxExternalSidecarBytes,
}) async {
  try {
    final len = entry.sizeBytes > 0
        ? entry.sizeBytes
        : await bridge.fileLength(entry.uri, root: root);
    if (len == null || len <= 0 || len > maxBytes) return null;
    return await bridge.readFileRange(entry.uri, 0, len, root: root);
  } on Exception {
    return null;
  }
}
