import 'dart:io';

import 'package:path_provider/path_provider.dart';
import 'package:yomu/src/data/shelf_failure.dart';
import 'package:yomu_local_archive/yomu_local_archive.dart';

/// 本地受管漫画存储根目录解析器（生产指向 `<ApplicationSupport>/local_comics`，单测注入临时目录）。
final class LocalComicsStorage {
  LocalComicsStorage({Future<Directory> Function()? rootResolver})
    : _rootResolver = rootResolver ?? _defaultRoot;

  final Future<Directory> Function() _rootResolver;

  static Future<Directory> _defaultRoot() async {
    final support = await getApplicationSupportDirectory();
    final dir = Directory('${support.path}/local_comics');
    if (!await dir.exists()) {
      await dir.create(recursive: true);
    }
    return dir;
  }

  Future<Directory> rootDirectory() async {
    final dir = await _rootResolver();
    if (!await dir.exists()) {
      await dir.create(recursive: true);
    }
    return dir;
  }

  Future<File> resolveFile(String relativePath) async {
    final clean = _sanitizeRelativePath(relativePath);
    final root = await rootDirectory();
    final rootNorm = root.path.replaceAll(r'\', '/');
    final prefix = rootNorm.endsWith('/') ? rootNorm : '$rootNorm/';
    return File('$prefix$clean');
  }

  Future<Directory> resolveDirectory(String relativePath) async {
    final clean = _sanitizeRelativePath(relativePath);
    final root = await rootDirectory();
    final rootNorm = root.path.replaceAll(r'\', '/');
    final prefix = rootNorm.endsWith('/') ? rootNorm : '$rootNorm/';
    return Directory('$prefix$clean');
  }

  static String _sanitizeRelativePath(String raw) {
    final norm = raw.replaceAll(r'\', '/').trim();
    final stripped = norm.startsWith('/') ? norm.substring(1) : norm;
    final parts = stripped.split('/');
    if (stripped.isEmpty || parts.contains('..')) {
      throw const ArchiveException(
        ArchiveErrorKind.corruptedArchive,
        'Invalid local relative path',
      );
    }
    return stripped;
  }
}

/// 将底层本地归档异常映射为 UI 可识别的 [ShelfFailure]。
///
/// `ioError` 的语义取决于这本书在哪里：受管沙盒里多半是"文件被删了"，
/// 外部网盘挂载则是"挂载掉线"，所以由调用方用 [ioKind] 指明上下文；
/// 其余种类一律给出**准确**原因，绝不再把损坏 / 格式不支持 / 无图片页
/// 统一说成"已加密"或"加载失败"。
ShelfFailure shelfFailureFromArchive(
  ArchiveException error, {
  ShelfFailureKind ioKind = ShelfFailureKind.fileMissing,
}) {
  return switch (error.kind) {
    ArchiveErrorKind.fileMissing => const FileMissingFailure(),
    ArchiveErrorKind.ioError => switch (ioKind) {
      ShelfFailureKind.mountUnavailable => const MountUnavailableFailure(),
      ShelfFailureKind.permissionDenied => const PermissionDeniedFailure(),
      ShelfFailureKind.mountUnsupported => const MountUnsupportedFailure(),
      _ => const FileMissingFailure(),
    },
    ArchiveErrorKind.permissionDenied => const PermissionDeniedFailure(),
    ArchiveErrorKind.mountUnavailable => const MountUnavailableFailure(),
    ArchiveErrorKind.cloudPlaceholderDownloading =>
      const CloudPlaceholderFailure(),
    ArchiveErrorKind.pageOutOfRange => const PageOutOfRangeFailure(),
    ArchiveErrorKind.encryptedArchive => const EncryptedArchiveFailure(),
    ArchiveErrorKind.encryptedPdfUnsupported =>
      const EncryptedPdfUnsupportedFailure(),
    ArchiveErrorKind.emptyFile => const EmptyFileFailure(),
    ArchiveErrorKind.unsupportedContainer ||
    ArchiveErrorKind.unsupportedCompression => const UnsupportedFormatFailure(),
    ArchiveErrorKind.corruptedArchive => const CorruptFileFailure(),
    ArchiveErrorKind.noImages => const NoImagesFailure(),
    ArchiveErrorKind.textOnlyEpub => const TextOnlyBookFailure(),
  };
}
