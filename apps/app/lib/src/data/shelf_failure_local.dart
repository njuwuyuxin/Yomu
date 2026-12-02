part of 'shelf_failure.dart';

/// 本地书籍/挂载相关失败：语义与文案都固定，UI 只按 [kind] 取本地化文案。
abstract class LocalBookFailure extends ShelfFailure {
  const LocalBookFailure(this.kind, String message, {super.hint})
    : super(message);

  @override
  final ShelfFailureKind kind;
}

/// 本地加密归档或加密 PDF 需要密码解锁。
class EncryptedArchiveFailure extends LocalBookFailure {
  const EncryptedArchiveFailure()
    : super(
        ShelfFailureKind.encrypted,
        'Encrypted comic',
        hint: 'This file is password-protected. Enter the password to unlock.',
      );
}

/// 加密 PDF 在当前系统版本不支持原生密码解锁。
class EncryptedPdfUnsupportedFailure extends LocalBookFailure {
  const EncryptedPdfUnsupportedFailure()
    : super(
        ShelfFailureKind.encryptedPdfUnsupported,
        'Encrypted PDF unsupported on this system',
        hint: 'Remove the PDF password or read it on a system that can decrypt it.',
      );
}

/// 文件/目录已经不在了。
class FileMissingFailure extends LocalBookFailure {
  const FileMissingFailure()
    : super(
        ShelfFailureKind.fileMissing,
        'File is missing',
        hint:
            'It may have been moved or deleted. Rescan this folder to refresh.',
      );
}

/// 挂载目录当前连不上（设备离线 / 网盘断开）。
class MountUnavailableFailure extends LocalBookFailure {
  const MountUnavailableFailure()
    : super(
        ShelfFailureKind.mountUnavailable,
        'Mounted folder unreachable',
        hint:
            'Check that the share, NAS or SD card is still online, then retry.',
      );
}

/// 当前设备不支持该挂载/读取方式。
class MountUnsupportedFailure extends LocalBookFailure {
  const MountUnsupportedFailure()
    : super(
        ShelfFailureKind.mountUnsupported,
        'Unsupported on this device',
        hint: 'This mount or format needs a capability this device does not have.',
      );
}

/// 目录授权被回收，需要重新授权。
class PermissionDeniedFailure extends LocalBookFailure {
  const PermissionDeniedFailure()
    : super(
        ShelfFailureKind.permissionDenied,
        'Folder access revoked',
        hint: 'Re-authorize this folder in the local library center.',
      );
}

/// 挂载账号密码失效。
class MountAuthFailure extends LocalBookFailure {
  const MountAuthFailure()
    : super(
        ShelfFailureKind.mountAuthFailed,
        'Share sign-in failed',
        hint: 'Check the username and password for this share.',
      );
}

/// 文件损坏 / 不完整。
class CorruptFileFailure extends LocalBookFailure {
  const CorruptFileFailure()
    : super(
        ShelfFailureKind.corruptFile,
        'File is damaged',
        hint: 'It is incomplete or scrambled. Re-download it or use another copy.',
      );
}

/// 格式或压缩算法不受支持。
class UnsupportedFormatFailure extends LocalBookFailure {
  const UnsupportedFormatFailure()
    : super(
        ShelfFailureKind.unsupportedFormat,
        'Unsupported format',
        hint: 'Yomu reads CBZ, ZIP, EPUB, CBT, PDF, CBR and 7z.',
      );
}

/// 没有可识别的漫画图片页。
class NoImagesFailure extends LocalBookFailure {
  const NoImagesFailure()
    : super(
        ShelfFailureKind.noImages,
        'No comic pages found',
        hint: 'No readable image pages (JPG, PNG, WebP, AVIF) in this file or folder.',
      );
}

/// 0 字节空文件。
class EmptyFileFailure extends LocalBookFailure {
  const EmptyFileFailure()
    : super(
        ShelfFailureKind.emptyFile,
        'File is empty',
        hint: 'The file is 0 bytes — the download probably did not finish.',
      );
}

/// 纯文字电子书。
class TextOnlyBookFailure extends LocalBookFailure {
  const TextOnlyBookFailure()
    : super(
        ShelfFailureKind.textOnlyBook,
        'Text-only e-book',
        hint: 'Yomu reads comics and artbooks; this EPUB has no image pages.',
      );
}

/// 页码越界。
class PageOutOfRangeFailure extends LocalBookFailure {
  const PageOutOfRangeFailure()
    : super(
        ShelfFailureKind.pageOutOfRange,
        'Page not found',
        hint: 'The page count may have changed. Reopen the book to refresh it.',
      );
}

/// 页图字节无法解码。
class PageImageDecodeFailure extends LocalBookFailure {
  const PageImageDecodeFailure()
    : super(
        ShelfFailureKind.pageImageDecodeFailed,
        'This page cannot be shown',
        hint:
            'The image data is damaged or unsupported. You can skip this page.',
      );
}

/// iCloud 云端占位文件还没下载完。
class CloudPlaceholderFailure extends LocalBookFailure {
  const CloudPlaceholderFailure()
    : super(
        ShelfFailureKind.cloudPlaceholder,
        'Downloading from iCloud',
        hint: 'This file is still in iCloud. Retry once the download finishes.',
      );
}

/// 设备存储空间不足。
class DiskFullFailure extends LocalBookFailure {
  const DiskFullFailure()
    : super(
        ShelfFailureKind.diskFull,
        'Storage is full',
        hint: 'Free up some space on this device and try again.',
      );
}

/// 本地磁盘或数据库写入失败。
class StorageWriteFailure extends LocalBookFailure {
  const StorageWriteFailure()
    : super(
        ShelfFailureKind.storageWriteFailed,
        'Could not save to device storage',
        hint: 'Check available space and permissions, then try again.',
      );
}

/// 系统剪贴板读写失败。
class ClipboardFailure extends LocalBookFailure {
  const ClipboardFailure()
    : super(
        ShelfFailureKind.clipboardFailed,
        'Could not access the clipboard',
        hint:
            'The system clipboard is unavailable right now. Please try again.',
      );
}

/// 唤起系统分享面板失败。
class ShareFailure extends LocalBookFailure {
  const ShareFailure()
    : super(
        ShelfFailureKind.shareFailed,
        'Could not open the share sheet',
        hint: 'Try copying instead, or make sure a sharing app is available.',
      );
}

/// 用户取消。
class CancelledFailure extends LocalBookFailure {
  const CancelledFailure()
    : super(
        ShelfFailureKind.cancelled,
        'Cancelled',
        hint: 'Nothing was lost — books already indexed are still here.',
      );
}
