import 'dart:io';

import 'package:yomu/src/data/shelf_failure.dart';
import 'package:yomu_platform/yomu_platform.dart';

/// 将外部挂载目录异常统一映射为 UI 可识别的 [ShelfFailure]。
ShelfFailure shelfFailureFromExternalRoot(
  ExternalRootException error,
) => switch (error.kind) {
  ExternalRootErrorKind.authFailed => const MountAuthFailure(),
  ExternalRootErrorKind.certificateUntrusted => const CertificateFailure(),
  ExternalRootErrorKind.notFound => const FileMissingFailure(),
  ExternalRootErrorKind.networkUnreachable => const MountUnavailableFailure(),
  ExternalRootErrorKind.cancelled => const CancelledFailure(),
  ExternalRootErrorKind.permissionRevoked => const PermissionDeniedFailure(),
  ExternalRootErrorKind.unsupported => const MountUnsupportedFailure(),
  ExternalRootErrorKind.treeIncomplete => const MountUnavailableFailure(),
  ExternalRootErrorKind.ioError => const MountUnavailableFailure(),
};

/// 将底层 [FileSystemException] 映射为语义化的 [ShelfFailure]。
///
/// 常见 OS 错误码：
/// - POSIX ENOSPC (28) / Linux EDQUOT (122) / macOS EDQUOT (69) / Windows ERROR_DISK_FULL (112) → [DiskFullFailure]
/// - POSIX ENOENT (2) / Windows ERROR_FILE_NOT_FOUND (2) / ERROR_PATH_NOT_FOUND (3) → [FileMissingFailure]
/// - POSIX EACCES (13) / EPERM (1) / Windows ERROR_ACCESS_DENIED (5) → [PermissionDeniedFailure]
/// - 其余本地文件读写异常（EROFS / EIO / 文件被占用等）→ [StorageWriteFailure]
ShelfFailure shelfFailureFromFileSystem(FileSystemException error) {
  final code = error.osError?.errorCode;
  if (code == 28 || code == 69 || code == 112 || code == 122) {
    return const DiskFullFailure();
  }
  final combined = '${error.message} ${error.osError?.message ?? ''}'
      .toLowerCase();
  if (combined.contains('no space') ||
      combined.contains('disk full') ||
      combined.contains('not enough space')) {
    return const DiskFullFailure();
  }
  if (code == 2 || code == 3) {
    return const FileMissingFailure();
  }
  if (code == 1 || code == 5 || code == 13) {
    return const PermissionDeniedFailure();
  }
  return const StorageWriteFailure();
}
