import 'package:flutter/foundation.dart';
import 'package:yomu/l10n/app_localizations.dart';
import 'package:yomu/src/data/shelf_failure.dart';

/// 把数据层的密封失败类型 [ShelfFailure] 直接翻译成本地化文案（I18N-01）。
///
/// 仅维护一份针对 `sealed class ShelfFailure` 的单一穷尽 `switch`，
/// 同时产出 `(title, hint)`：新增任何 `ShelfFailure` 子类时编译器强制在此补齐文案。
extension ShelfFailureText on AppLocalizations {
  /// iOS 版尚未接入原生 CBR/CB7 解码桥（见 ADR 0016），
  /// 因此通用的「支持 CBR/CB7」文案在 iOS 上会误导用户，必须换成如实提示。
  bool get _iosNativeArchiveUnavailable =>
      defaultTargetPlatform == TargetPlatform.iOS;

  ({String title, String hint}) _failureCopy(ShelfFailure failure) =>
      switch (failure) {
        AuthFailure() => (title: failureAuthTitle, hint: failureAuthHint),
        NetworkFailure() => (
          title: failureNetworkTitle,
          hint: failureNetworkHint,
        ),
        ServerFailure() => (title: failureServerTitle, hint: failureServerHint),
        ProtocolFailure() || BadRequestFailure() => (
          title: failureProtocolTitle,
          hint: failureProtocolHint,
        ),
        NotFoundFailure() => (
          title: failureNotFoundTitle,
          hint: failureNotFoundHint,
        ),
        CertificateFailure() => (
          title: failureCertificateTitle,
          hint: failureCertificateHint,
        ),
        EncryptedArchiveFailure() => (
          title: failureEncryptedTitle,
          hint: failureEncryptedHint,
        ),
        EncryptedPdfUnsupportedFailure() => (
          title: failureEncryptedPdfUnsupportedTitle,
          hint: failureEncryptedPdfUnsupportedHint,
        ),
        UnexpectedFailure() => (
          title: failureUnexpectedTitle,
          hint: failureUnexpectedHint,
        ),
        FileMissingFailure() => (
          title: failureFileMissingTitle,
          hint: failureFileMissingHint,
        ),
        MountUnavailableFailure() => (
          title: failureMountUnavailableTitle,
          hint: failureMountUnavailableHint,
        ),
        MountUnsupportedFailure() => (
          title: failureMountUnsupportedTitle,
          hint: failureMountUnsupportedHint,
        ),
        PermissionDeniedFailure() => (
          title: failurePermissionDeniedTitle,
          hint: failurePermissionDeniedHint,
        ),
        MountAuthFailure() => (
          title: failureMountAuthFailedTitle,
          hint: failureMountAuthFailedHint,
        ),
        CorruptFileFailure() => (
          title: failureCorruptFileTitle,
          hint: failureCorruptFileHint,
        ),
        UnsupportedFormatFailure() => (
          title: failureUnsupportedFormatTitle,
          hint: _iosNativeArchiveUnavailable
              ? failureUnsupportedFormatIosHint
              : failureUnsupportedFormatHint,
        ),
        NoImagesFailure() => (
          title: failureNoImagesTitle,
          hint: failureNoImagesHint,
        ),
        EmptyFileFailure() => (
          title: failureEmptyFileTitle,
          hint: failureEmptyFileHint,
        ),
        TextOnlyBookFailure() => (
          title: failureTextOnlyBookTitle,
          hint: failureTextOnlyBookHint,
        ),
        PageOutOfRangeFailure() => (
          title: failurePageOutOfRangeTitle,
          hint: failurePageOutOfRangeHint,
        ),
        PageImageDecodeFailure() => (
          title: failurePageImageDecodeFailedTitle,
          hint: failurePageImageDecodeFailedHint,
        ),
        CloudPlaceholderFailure() => (
          title: failureCloudPlaceholderTitle,
          hint: failureCloudPlaceholderHint,
        ),
        DiskFullFailure() => (
          title: failureDiskFullTitle,
          hint: failureDiskFullHint,
        ),
        StorageWriteFailure() => (
          title: failureStorageWriteFailedTitle,
          hint: failureStorageWriteFailedHint,
        ),
        ClipboardFailure() => (
          title: failureClipboardFailedTitle,
          hint: failureClipboardFailedHint,
        ),
        ShareFailure() => (
          title: failureShareFailedTitle,
          hint: failureShareFailedHint,
        ),
        CancelledFailure() => (
          title: failureCancelledTitle,
          hint: failureCancelledHint,
        ),
      };

  String failureTitle(ShelfFailure failure) => _failureCopy(failure).title;

  String failureHint(ShelfFailure failure) => _failureCopy(failure).hint;
}

/// 任意错误 → [ShelfFailure]。**未知类型一律 `UnexpectedFailure`**，绝不把原始 `Object` 拼进界面。
ShelfFailure failureOf(Object? error) =>
    error is ShelfFailure ? error : const UnexpectedFailure('');
