import 'package:yomu/l10n/app_localizations.dart';
import 'package:yomu/src/data/shelf_failure.dart';

/// 把数据层的失败类型翻译成本地化文案（I18N-01）。
///
/// 数据层只带 `kind`，文案全部在 ARB 里：切到中文时连接失败/书架失败
/// 会跟着变成中文，而不是把数据层写死的英文句子直接甩给用户。
///
/// 每个 kind 都必须是**准确**的：损坏、格式不支持、授权失效、断网、
/// 图片解码失败各有各的说法，不再共用"加载失败 / 已加密"这种兜底句。
extension ShelfFailureText on AppLocalizations {
  String failureTitle(ShelfFailureKind kind) => switch (kind) {
    ShelfFailureKind.auth => failureAuthTitle,
    ShelfFailureKind.network => failureNetworkTitle,
    ShelfFailureKind.server => failureServerTitle,
    ShelfFailureKind.protocol => failureProtocolTitle,
    ShelfFailureKind.notFound => failureNotFoundTitle,
    ShelfFailureKind.certificate => failureCertificateTitle,
    ShelfFailureKind.encrypted => failureEncryptedTitle,
    ShelfFailureKind.encryptedPdfUnsupported =>
      failureEncryptedPdfUnsupportedTitle,
    ShelfFailureKind.unexpected => failureUnexpectedTitle,
    ShelfFailureKind.fileMissing => failureFileMissingTitle,
    ShelfFailureKind.mountUnavailable => failureMountUnavailableTitle,
    ShelfFailureKind.mountUnsupported => failureMountUnsupportedTitle,
    ShelfFailureKind.permissionDenied => failurePermissionDeniedTitle,
    ShelfFailureKind.mountAuthFailed => failureMountAuthFailedTitle,
    ShelfFailureKind.corruptFile => failureCorruptFileTitle,
    ShelfFailureKind.unsupportedFormat => failureUnsupportedFormatTitle,
    ShelfFailureKind.noImages => failureNoImagesTitle,
    ShelfFailureKind.emptyFile => failureEmptyFileTitle,
    ShelfFailureKind.textOnlyBook => failureTextOnlyBookTitle,
    ShelfFailureKind.pageOutOfRange => failurePageOutOfRangeTitle,
    ShelfFailureKind.pageImageDecodeFailed => failurePageImageDecodeFailedTitle,
    ShelfFailureKind.cloudPlaceholder => failureCloudPlaceholderTitle,
    ShelfFailureKind.diskFull => failureDiskFullTitle,
    ShelfFailureKind.storageWriteFailed => failureStorageWriteFailedTitle,
    ShelfFailureKind.clipboardFailed => failureClipboardFailedTitle,
    ShelfFailureKind.shareFailed => failureShareFailedTitle,
    ShelfFailureKind.cancelled => failureCancelledTitle,
  };

  String failureHint(ShelfFailureKind kind) => switch (kind) {
    ShelfFailureKind.auth => failureAuthHint,
    ShelfFailureKind.network => failureNetworkHint,
    ShelfFailureKind.server => failureServerHint,
    ShelfFailureKind.protocol => failureProtocolHint,
    ShelfFailureKind.notFound => failureNotFoundHint,
    ShelfFailureKind.certificate => failureCertificateHint,
    ShelfFailureKind.encrypted => failureEncryptedHint,
    ShelfFailureKind.encryptedPdfUnsupported =>
      failureEncryptedPdfUnsupportedHint,
    ShelfFailureKind.unexpected => failureUnexpectedHint,
    ShelfFailureKind.fileMissing => failureFileMissingHint,
    ShelfFailureKind.mountUnavailable => failureMountUnavailableHint,
    ShelfFailureKind.mountUnsupported => failureMountUnsupportedHint,
    ShelfFailureKind.permissionDenied => failurePermissionDeniedHint,
    ShelfFailureKind.mountAuthFailed => failureMountAuthFailedHint,
    ShelfFailureKind.corruptFile => failureCorruptFileHint,
    ShelfFailureKind.unsupportedFormat => failureUnsupportedFormatHint,
    ShelfFailureKind.noImages => failureNoImagesHint,
    ShelfFailureKind.emptyFile => failureEmptyFileHint,
    ShelfFailureKind.textOnlyBook => failureTextOnlyBookHint,
    ShelfFailureKind.pageOutOfRange => failurePageOutOfRangeHint,
    ShelfFailureKind.pageImageDecodeFailed => failurePageImageDecodeFailedHint,
    ShelfFailureKind.cloudPlaceholder => failureCloudPlaceholderHint,
    ShelfFailureKind.diskFull => failureDiskFullHint,
    ShelfFailureKind.storageWriteFailed => failureStorageWriteFailedHint,
    ShelfFailureKind.clipboardFailed => failureClipboardFailedHint,
    ShelfFailureKind.shareFailed => failureShareFailedHint,
    ShelfFailureKind.cancelled => failureCancelledHint,
  };
}

/// 任意错误 → 种类。**未知类型一律 `unexpected`**，绝不把 `Object` 拼进界面。
ShelfFailureKind failureKindOf(Object? error) =>
    error is ShelfFailure ? error.kind : ShelfFailureKind.unexpected;
