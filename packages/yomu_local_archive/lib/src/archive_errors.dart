import 'dart:io';
import 'dart:typed_data';

/// 通过文件头魔数（Magic Bytes）识别出的真实容器格式。
///
/// 民间漫画资源常出现伪后缀（例如把 ZIP 压缩包命名为 `.cbr`），
/// 读取前先嗅探文件头以真实二进制签名判定。ZIP/RAR/7z/PDF 只需前 8 字节，
/// TAR 需要 262 字节，MOBI 的 `BOOKMOBI` 位于偏移 60，因此调用方建议传 ≥ 80 字节。
enum ContainerMagic { zip, tar, rar4, rar5, sevenZip, pdf, mobi, unknown }

/// 本地归档解析失败的结构化原因。
enum ArchiveErrorKind {
  /// 空文件（0 字节）。
  emptyFile,

  /// 识别出是 RAR / 7z / PDF 等当前纯 ZIP 读取器不支持的容器。
  unsupportedContainer,

  /// 文件截断、签名错乱或中央目录损坏。
  corruptedArchive,

  /// 压缩包带密码加密。
  encryptedArchive,

  /// 加密 PDF 在当前系统版本不支持原生密码解锁（如 Android 14 及以下）。
  encryptedPdfUnsupported,

  /// 使用了非 Stored(0) / Deflate(8) 的冷门压缩算法（如 BZip2 / LZMA）。
  unsupportedCompression,

  /// 归档合法，但内部没有任何受支持的漫画图片页。
  noImages,

  /// 检测到纯文字流式电子书 EPUB（非漫画/画集），按产品边界明确提示用户。
  textOnlyEpub,

  /// 请求的 1 基页码越界。
  pageOutOfRange,

  /// 文件或目录已不存在（被移动、重命名或删除）。
  fileMissing,

  /// 底层文件句柄被系统拒绝（SAF / iCloud 授权失效、存储权限被回收）。
  permissionDenied,

  /// 外部挂载根已失效（挂载被卸载或记录缺失），需要重新授权 / 重新挂载。
  mountUnavailable,

  /// iCloud 云端占位文件尚未下载到本机。
  cloudPlaceholderDownloading,

  /// 其他底层读取失败（磁盘错误、短读、通道异常）。
  ioError,
}

/// 本地归档引擎统一抛出的密封异常。
final class ArchiveException implements Exception {
  const ArchiveException(this.kind, [this.detail]) : detectedMagic = null;

  const ArchiveException.unsupportedContainer(
    ContainerMagic this.detectedMagic, [
    this.detail,
  ]) : kind = ArchiveErrorKind.unsupportedContainer;

  const ArchiveException.fileMissing([this.detail])
    : kind = ArchiveErrorKind.fileMissing,
      detectedMagic = null;

  const ArchiveException.permissionDenied([this.detail])
    : kind = ArchiveErrorKind.permissionDenied,
      detectedMagic = null;

  const ArchiveException.mountUnavailable([this.detail])
    : kind = ArchiveErrorKind.mountUnavailable,
      detectedMagic = null;

  final ArchiveErrorKind kind;
  final String? detail;

  /// 若 [kind] 为 [ArchiveErrorKind.unsupportedContainer]，给出识别到的真实容器类型。
  final ContainerMagic? detectedMagic;

  @override
  String toString() => detail == null
      ? 'ArchiveException(${kind.name})'
      : 'ArchiveException(${kind.name}: $detail)';
}

/// 把 `dart:io` 的文件系统异常翻译成结构化归档异常。
///
/// 之前所有读写失败都被压成 `ioError`，UI 只能笼统提示；按 errno 区分
/// 「文件不在了」（ENOENT）与「没有权限」（EACCES / Windows 拒绝访问）后，
/// 用户才能看到可操作的提示（重新授权 vs 重新扫描）。
ArchiveException archiveExceptionFromFileSystem(FileSystemException error) {
  final code = error.osError?.errorCode;
  final kind = switch (code) {
    2 || 3 => ArchiveErrorKind.fileMissing,
    5 || 13 => ArchiveErrorKind.permissionDenied,
    _ => ArchiveErrorKind.ioError,
  };
  return ArchiveException(kind, error.message);
}

/// 读取文件起始字节（建议 ≥ 8 字节）嗅探真实容器类型。
ContainerMagic sniffContainerMagic(Uint8List header) {
  if (header.length >= 4 &&
      header[0] == 0x50 &&
      header[1] == 0x4B &&
      ((header[2] == 0x03 && header[3] == 0x04) ||
          (header[2] == 0x05 && header[3] == 0x06) ||
          (header[2] == 0x07 && header[3] == 0x08))) {
    return ContainerMagic.zip;
  }

  if (header.length >= 8 &&
      header[0] == 0x52 &&
      header[1] == 0x61 &&
      header[2] == 0x72 &&
      header[3] == 0x21 &&
      header[4] == 0x1A &&
      header[5] == 0x07) {
    if (header[6] == 0x01 && header[7] == 0x00) return ContainerMagic.rar5;
    if (header[6] == 0x00) return ContainerMagic.rar4;
  }

  if (header.length >= 6 &&
      header[0] == 0x37 &&
      header[1] == 0x7A &&
      header[2] == 0xBC &&
      header[3] == 0xAF &&
      header[4] == 0x27 &&
      header[5] == 0x1C) {
    return ContainerMagic.sevenZip;
  }

  if (header.length >= 4 &&
      header[0] == 0x25 &&
      header[1] == 0x50 &&
      header[2] == 0x44 &&
      header[3] == 0x46) {
    return ContainerMagic.pdf;
  }

  // POSIX ustar TAR 签名位于偏移 257 处的 ASCII "ustar"
  if (header.length >= 262 &&
      header[257] == 0x75 &&
      header[258] == 0x73 &&
      header[259] == 0x74 &&
      header[260] == 0x61 &&
      header[261] == 0x72) {
    return ContainerMagic.tar;
  }

  // PalmDB 头中偏移 60 / 64 的 type + creator 为 "BOOK" + "MOBI"。
  // 这两个字段不在文件最前 16 字节内，调用方必须至少传入 68 字节（建议 80）。
  if (header.length >= 68 &&
      header[60] == 0x42 &&
      header[61] == 0x4F &&
      header[62] == 0x4F &&
      header[63] == 0x4B &&
      header[64] == 0x4D &&
      header[65] == 0x4F &&
      header[66] == 0x42 &&
      header[67] == 0x49) {
    return ContainerMagic.mobi;
  }

  return ContainerMagic.unknown;
}
