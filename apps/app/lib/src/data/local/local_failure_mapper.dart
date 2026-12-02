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
/// - POSIX ENOENT (2) / Windows ERROR_FILE_NOT_FOUND (2) / ERROR_PATH_NOT_FOUND (3) → [FileMissingFailure]
/// - POSIX EACCES (13) / EPERM (1) / Windows ERROR_ACCESS_DENIED (5) → [PermissionDeniedFailure]
ShelfFailure shelfFailureFromFileSystem(FileSystemException error) {
  final code = error.osError?.errorCode;
  if (code == 2 || code == 3) {
    return const FileMissingFailure();
  }
  if (code == 1 || code == 5 || code == 13) {
    return const PermissionDeniedFailure();
  }
  return UnexpectedFailure(error.message);
}
