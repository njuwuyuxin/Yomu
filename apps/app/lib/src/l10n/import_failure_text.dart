import 'package:flutter/foundation.dart';
import 'package:yomu/l10n/app_localizations.dart';
import 'package:yomu/src/data/local/local_comic_importer_models.dart';

/// 导入/扫描失败原因 → 本地化文案。
///
/// 之前这里只有一句"不支持或已加密的压缩包"，导致 JPG、授权失效、磁盘满、
/// 损坏文件全都被说成"已加密"。现在每个原因有自己的句子，用户照着提示就能处理。
extension ImportFailureText on AppLocalizations {
  /// iOS 版还没有原生 CBR/CB7 解码桥（ADR 0016），导入失败的文案不能照抄
  /// Android 的"支持 CBZ/ZIP/.../CBR/CB7"列表。
  bool get _iosNativeArchiveUnavailable =>
      defaultTargetPlatform == TargetPlatform.iOS;

  String importFailureReasonText(
    String fileName,
    ImportFailureReason reason,
  ) => switch (reason) {
    ImportFailureReason.emptyFile => importFailedEmpty(fileName),
    ImportFailureReason.unsupportedFormat =>
      _iosNativeArchiveUnavailable
          ? importFailedUnsupportedIos(fileName)
          : importFailedUnsupported(fileName),
    ImportFailureReason.encrypted => importFailedEncrypted(fileName),
    ImportFailureReason.encryptedPdfUnsupported =>
      importFailedEncryptedPdfUnsupported(fileName),
    ImportFailureReason.corrupted => importFailedCorrupted(fileName),
    ImportFailureReason.noImages => importFailedNoImages(fileName),
    ImportFailureReason.textOnlyEpub => importFailedTextOnlyEpub(fileName),
    ImportFailureReason.fileMissing => importFailedFileMissing(fileName),
    ImportFailureReason.permissionDenied => importFailedPermission(fileName),
    ImportFailureReason.mountAuthFailed => importFailedMountAuth(fileName),
    ImportFailureReason.mountUnreachable => importFailedUnreachable(fileName),
    ImportFailureReason.cloudPlaceholder => importFailedCloud(fileName),
    ImportFailureReason.diskFull => importFailedDiskFull(fileName),
    ImportFailureReason.incomplete => importFailedIncomplete(fileName),
    ImportFailureReason.cancelled => importFailedCanceled(fileName),
    ImportFailureReason.ioError => importFailedIo(fileName),
    ImportFailureReason.unknown => importFailedUnknown(fileName),
  };

  String importFailureItemText(ImportFailureItem failure) =>
      importFailureReasonText(failure.fileName, failure.reason);
}
