import 'package:komga_api/komga_api.dart';

/// 书架与本地/挂载层对 UI 暴露的统一失败类型（密封类即唯一真相源）。
///
/// 为什么不让 UI 直接用 `KomgaError` / `ArchiveException`：`screens/**` 禁止 import
/// `komga_api` 与数据底层（分层规则），且 UI 需要的是"能不能重试 / 要不要重新登录 /
/// 要不要输密码"这类语义。新增任何失败子类后，`failure_text.dart` 中的穷尽 `switch`
/// 会在编译期强制补齐中英文标题与提示文案，不再维护平行枚举。
sealed class ShelfFailure implements Exception {
  const ShelfFailure(this.message, {this.hint});

  /// 英文回退标题（正常路径经 `AppLocalizations.failureTitle` 渲染，
  /// 仅在无 Localizations 作用域的孤立组件测试中作为回退）。
  final String message;

  /// 英文回退提示文案。
  final String? hint;

  @override
  bool operator ==(Object other) =>
      identical(this, other) || other.runtimeType == runtimeType;

  @override
  int get hashCode => runtimeType.hashCode;

  @override
  String toString() => '$runtimeType: $message';
}

/// 凭据失效：重试没用，必须重新连接。
final class AuthFailure extends ShelfFailure {
  const AuthFailure()
    : super(
        'Session expired',
        hint: 'This API key may have been revoked. Sign out and connect again.',
      );
}

/// 网络不可达：可以重试，通常是地址/网络问题。
final class NetworkFailure extends ShelfFailure {
  const NetworkFailure()
    : super(
        'Cannot reach the server',
        hint: 'Check that this device and the server are on the same network.',
      );
}

/// 服务端 5xx：可退避重试。
final class ServerFailure extends ShelfFailure {
  const ServerFailure()
    : super(
        'Server error',
        hint: 'Try again later; check the Komga server logs if it persists.',
      );
}

/// 请求被拒/响应不可解析：多半是版本或反向代理问题。
final class ProtocolFailure extends ShelfFailure {
  const ProtocolFailure()
    : super(
        'Unexpected server response',
        hint: 'Make sure this address is Komga and the proxy is not rewriting it.',
      );
}

/// 证书不再受信任：用户接受过的那张证书变了（续期/被替换）。
///
/// 必须重新走一次连接流程让用户确认——静默接受新证书等于把 TOFU 作废。
final class CertificateFailure extends ShelfFailure {
  const CertificateFailure()
    : super(
        'Server certificate changed',
        hint: 'Reconnect and review the certificate before trusting it again.',
      );
}

/// 404 / 本地条目不存在：资源（书/系列/收藏集）已被删除或移除，原样重试不会恢复。
final class NotFoundFailure extends ShelfFailure {
  const NotFoundFailure()
    : super(
        'Content not found',
        hint: 'This comic may have been deleted or removed.',
      );
}

/// 400：请求参数被服务端拒绝（如页码越界），原样重放只会永久失败。
final class BadRequestFailure extends ShelfFailure {
  const BadRequestFailure()
    : super(
        'Request rejected by server',
        hint: 'Refresh from the server and try again.',
      );
}

/// 兜底：不该发生，但绝不让 UI 看到裸异常。
final class UnexpectedFailure extends ShelfFailure {
  const UnexpectedFailure(this.detail)
    : super('Failed to load', hint: 'Pull to refresh to try again.');

  final String detail;

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is UnexpectedFailure && other.detail == detail;

  @override
  int get hashCode => Object.hash(runtimeType, detail);
}

/// 本地加密归档或加密 PDF 需要密码解锁。
final class EncryptedArchiveFailure extends ShelfFailure {
  const EncryptedArchiveFailure()
    : super(
        'Encrypted comic',
        hint: 'This file is password-protected. Enter the password to unlock.',
      );
}

/// 加密 PDF 在当前系统版本不支持原生密码解锁。
final class EncryptedPdfUnsupportedFailure extends ShelfFailure {
  const EncryptedPdfUnsupportedFailure()
    : super(
        'Encrypted PDF unsupported on this system',
        hint: 'Remove the PDF password or read it on a system that can decrypt it.',
      );
}

/// 文件/目录已不存在（被移动、重命名或删除）。
final class FileMissingFailure extends ShelfFailure {
  const FileMissingFailure()
    : super(
        'File is missing',
        hint:
            'It may have been moved or deleted. Rescan this folder to refresh.',
      );
}

/// 外部挂载目录当前不可达（NAS / 网盘 / 存储卡离线）。
final class MountUnavailableFailure extends ShelfFailure {
  const MountUnavailableFailure()
    : super(
        'Mounted folder unreachable',
        hint:
            'Check that the share, NAS or SD card is still online, then retry.',
      );
}

/// 当前设备/版本不支持该挂载协议或文件格式的读取方式。
final class MountUnsupportedFailure extends ShelfFailure {
  const MountUnsupportedFailure()
    : super(
        'Unsupported on this device',
        hint: 'This mount or format needs a capability this device does not have.',
      );
}

/// 目录授权被系统回收（SAF / iCloud bookmark），需要重新授权。
final class PermissionDeniedFailure extends ShelfFailure {
  const PermissionDeniedFailure()
    : super(
        'Folder access revoked',
        hint: 'Re-authorize this folder in the local library center.',
      );
}

/// 挂载账号密码失效（WebDAV / SMB）。
final class MountAuthFailure extends ShelfFailure {
  const MountAuthFailure()
    : super(
        'Share sign-in failed',
        hint: 'Check the username and password for this share.',
      );
}

/// 文件损坏 / 不完整 / 中央目录错乱。
final class CorruptFileFailure extends ShelfFailure {
  const CorruptFileFailure()
    : super(
        'File is damaged',
        hint: 'It is incomplete or scrambled. Re-download it or use another copy.',
      );
}

/// 容器或压缩算法不受支持。
final class UnsupportedFormatFailure extends ShelfFailure {
  const UnsupportedFormatFailure()
    : super(
        'Unsupported format',
        hint: 'Yomu reads CBZ, ZIP, EPUB, MOBI, CBT, PDF, CBR, CB7 and 7z.',
      );
}

/// 容器/文件夹里没有可识别的漫画图片页。
final class NoImagesFailure extends ShelfFailure {
  const NoImagesFailure()
    : super(
        'No comic pages found',
        hint: 'No readable image pages (JPG, PNG, WebP, AVIF) in this file or folder.',
      );
}

/// 0 字节空文件（多半没下载完）。
final class EmptyFileFailure extends ShelfFailure {
  const EmptyFileFailure()
    : super(
        'File is empty',
        hint: 'The file is 0 bytes — the download probably did not finish.',
      );
}

/// 纯文字电子书（无图片页）。
final class TextOnlyBookFailure extends ShelfFailure {
  const TextOnlyBookFailure()
    : super(
        'Text-only e-book',
        hint: 'Yomu reads comics and artbooks; this EPUB has no image pages.',
      );
}

/// 页码越界或页表与文件不一致。
final class PageOutOfRangeFailure extends ShelfFailure {
  const PageOutOfRangeFailure()
    : super(
        'Page not found',
        hint: 'The page count may have changed. Reopen the book to refresh it.',
      );
}

/// 页图字节读到了，但无法解码（损坏 / 超大 / 非图片）。
final class PageImageDecodeFailure extends ShelfFailure {
  const PageImageDecodeFailure()
    : super(
        'This page cannot be shown',
        hint:
            'The image data is damaged or unsupported. You can skip this page.',
      );
}

/// iCloud 云端占位文件尚未下载。
final class CloudPlaceholderFailure extends ShelfFailure {
  const CloudPlaceholderFailure()
    : super(
        'Downloading from iCloud',
        hint: 'This file is still in iCloud. Retry once the download finishes.',
      );
}

/// 设备存储空间不足（ENOSPC / ERROR_DISK_FULL / SQLITE_FULL）。
final class DiskFullFailure extends ShelfFailure {
  const DiskFullFailure()
    : super(
        'Storage is full',
        hint: 'Free up some space on this device and try again.',
      );
}

/// 本地磁盘或数据库写入失败（I/O 错误、只读卷或数据库写入异常）。
final class StorageWriteFailure extends ShelfFailure {
  const StorageWriteFailure()
    : super(
        'Could not save to device storage',
        hint: 'Check available space and permissions, then try again.',
      );
}

/// 系统剪贴板读写失败。
final class ClipboardFailure extends ShelfFailure {
  const ClipboardFailure()
    : super(
        'Could not access the clipboard',
        hint:
            'The system clipboard is unavailable right now. Please try again.',
      );
}

/// 唤起系统分享面板或导出附件失败。
final class ShareFailure extends ShelfFailure {
  const ShareFailure()
    : super(
        'Could not open the share sheet',
        hint: 'Try copying instead, or make sure a sharing app is available.',
      );
}

/// 用户主动取消（不是故障）。
final class CancelledFailure extends ShelfFailure {
  const CancelledFailure()
    : super(
        'Cancelled',
        hint: 'Nothing was lost — books already indexed are still here.',
      );
}

/// 把 `KomgaError`（sealed）翻译成 UI 语义。
ShelfFailure shelfFailureOf(KomgaError error) => switch (error) {
  KomgaAuthError() => const AuthFailure(),
  KomgaNetworkError() => const NetworkFailure(),
  KomgaServerError() => const ServerFailure(),
  KomgaCancelledError() => const NetworkFailure(),
  KomgaTlsError() => const CertificateFailure(),
  KomgaNotFoundError() => const NotFoundFailure(),
  KomgaBadRequestError() => const BadRequestFailure(),
  KomgaProtocolError() || KomgaHttpsRequiredError() => const ProtocolFailure(),
};
