import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:komga_api/komga_api.dart';
import 'package:yomu/l10n/app_localizations.dart';
import 'package:yomu/src/data/local/local_comic_importer_models.dart';
import 'package:yomu/src/data/shelf_failure.dart';
import 'package:yomu/src/l10n/connection_failure_text.dart';
import 'package:yomu/src/l10n/failure_text.dart';
import 'package:yomu/src/l10n/import_failure_text.dart';
import 'package:yomu/src/session/session_controller.dart';
import 'package:yomu/src/widgets/remote_directory_picker_sheet.dart';
import 'package:yomu_platform/yomu_platform.dart';

/// I18N-01：失败类型 → 本地化文案。
void main() {
  Future<AppLocalizations> load(Locale locale) =>
      AppLocalizations.delegate.load(locale);

  test('每种失败都有 zh / en 两套文案，且中文不是英文原样', () async {
    final en = await load(const Locale('en'));
    final zh = await load(const Locale('zh'));

    const allFailures = <ShelfFailure>[
      AuthFailure(),
      NetworkFailure(),
      ServerFailure(),
      ProtocolFailure(),
      BadRequestFailure(),
      NotFoundFailure(),
      CertificateFailure(),
      EncryptedArchiveFailure(),
      EncryptedPdfUnsupportedFailure(),
      UnexpectedFailure('detail'),
      FileMissingFailure(),
      MountUnavailableFailure(),
      MountUnsupportedFailure(),
      PermissionDeniedFailure(),
      MountAuthFailure(),
      CorruptFileFailure(),
      UnsupportedFormatFailure(),
      NoImagesFailure(),
      EmptyFileFailure(),
      TextOnlyBookFailure(),
      PageOutOfRangeFailure(),
      PageImageDecodeFailure(),
      CloudPlaceholderFailure(),
      DiskFullFailure(),
      StorageWriteFailure(),
      ClipboardFailure(),
      ShareFailure(),
      CancelledFailure(),
    ];

    for (final failure in allFailures) {
      final enTitle = en.failureTitle(failure);
      final zhTitle = zh.failureTitle(failure);
      expect(enTitle.trim(), isNotEmpty);
      expect(zhTitle.trim(), isNotEmpty);
      expect(zhTitle, isNot(enTitle), reason: '$failure 的中文标题没有翻译');
      // 中文里至少有一个汉字（防止直接 copy 英文）。
      expect(
        RegExp('[\u4e00-\u9fa5]').hasMatch(zhTitle),
        isTrue,
        reason: '$failure 的中文标题不含汉字',
      );
      expect(zh.failureHint(failure).trim(), isNotEmpty);
    }
  });

  test('iOS 版没有 CBR/CB7 原生桥：文案如实说"暂不支持"，不照抄 Android 支持列表', () async {
    final en = await load(const Locale('en'));
    final zh = await load(const Locale('zh'));
    addTearDown(() => debugDefaultTargetPlatformOverride = null);

    const unsupportedItem = ImportFailureItem(
      fileName: 'vol01.cbr',
      reason: ImportFailureReason.unsupportedFormat,
    );

    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    expect(
      zh.failureHint(const UnsupportedFormatFailure()),
      contains('Yomu 支持'),
    );
    expect(zh.importFailureItemText(unsupportedItem), contains('Yomu 支持'));

    debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
    final zhHint = zh.failureHint(const UnsupportedFormatFailure());
    expect(zhHint, contains('iOS'));
    expect(zhHint, contains('CBZ'));
    expect(zhHint, isNot(contains('Yomu 支持')));

    final zhImport = zh.importFailureItemText(unsupportedItem);
    expect(zhImport, contains('iOS'));
    expect(zhImport, contains('CBZ'));
    expect(zhImport, isNot(contains('Yomu 支持')));

    expect(en.failureHint(const UnsupportedFormatFailure()), contains('iOS'));
    expect(en.importFailureItemText(unsupportedItem), contains('iOS'));
  });

  test('热力图月份缩写走 ARB（1..12 月均完整本地化）', () async {
    final en = await load(const Locale('en'));
    final zh = await load(const Locale('zh'));
    const expectedEn = <String>[
      'Jan',
      'Feb',
      'Mar',
      'Apr',
      'May',
      'Jun',
      'Jul',
      'Aug',
      'Sep',
      'Oct',
      'Nov',
      'Dec',
    ];
    for (var m = 1; m <= 12; m++) {
      expect(en.insightsShortMonth('m$m'), expectedEn[m - 1]);
      expect(zh.insightsShortMonth('m$m'), '$m月');
    }
  });

  test('KomgaError → ShelfFailure 的类型映射完整', () {
    expect(shelfFailureOf(const KomgaAuthError('401')), isA<AuthFailure>());
    expect(
      shelfFailureOf(const KomgaNetworkError('offline')),
      isA<NetworkFailure>(),
    );
    expect(
      shelfFailureOf(const KomgaServerError('500', statusCode: 500)),
      isA<ServerFailure>(),
    );
    expect(
      shelfFailureOf(const KomgaProtocolError('bad')),
      isA<ProtocolFailure>(),
    );
    expect(
      shelfFailureOf(const KomgaNotFoundError('404')),
      isA<NotFoundFailure>(),
    );
    expect(
      shelfFailureOf(const KomgaTlsError('changed')),
      isA<CertificateFailure>(),
    );
  });

  test('NotFoundFailure 提示不误导为 Komga 反向代理问题', () async {
    final en = await load(const Locale('en'));
    final zh = await load(const Locale('zh'));

    expect(zh.failureHint(const NotFoundFailure()), isNot(contains('Komga')));
    expect(zh.failureHint(const NotFoundFailure()), isNot(contains('反向代理')));
    expect(en.failureHint(const NotFoundFailure()), isNot(contains('Komga')));
    expect(en.failureHint(const NotFoundFailure()), isNot(contains('proxy')));
  });

  test('未知错误一律归类为 UnexpectedFailure，不把原对象拼进界面', () async {
    final zh = await load(const Locale('zh'));

    expect(failureOf(StateError('boom')), isA<UnexpectedFailure>());
    expect(failureOf(null), isA<UnexpectedFailure>());
    expect(
      failureOf(const UnexpectedFailure('detail')),
      const UnexpectedFailure('detail'),
    );

    // 文案里不会出现原始异常文本。
    final title = zh.failureTitle(failureOf(StateError('boom')));
    expect(title, isNot(contains('boom')));
  });

  test('扫描失败提示按真实原因区分，不再一律说"连不上远程服务器"', () async {
    final zh = await load(const Locale('zh'));
    final en = await load(const Locale('en'));

    expect(
      remoteMountErrorText(zh, ExternalRootErrorKind.permissionRevoked),
      contains('授权'),
    );
    expect(
      remoteMountErrorText(zh, ExternalRootErrorKind.treeIncomplete),
      contains('索引'),
    );
    expect(
      remoteMountErrorText(zh, ExternalRootErrorKind.networkUnreachable),
      isNot(contains('授权')),
    );
    expect(
      remoteMountErrorText(en, ExternalRootErrorKind.permissionRevoked),
      isNot(contains('remote server')),
    );
    expect(
      remoteMountErrorText(zh, ExternalRootErrorKind.treeIncomplete),
      isNot(contains('远程服务器')),
    );
  });

  test('导入失败文案按原因准确：损坏的 JPG 绝不说"已加密"', () async {
    final zh = await load(const Locale('zh'));
    final en = await load(const Locale('en'));

    const corrupted = ImportFailureItem(
      fileName: '001.jpg',
      reason: ImportFailureReason.corrupted,
    );
    const encrypted = ImportFailureItem(
      fileName: 'secret.cbz',
      reason: ImportFailureReason.encrypted,
    );
    expect(zh.importFailureItemText(corrupted), isNot(contains('加密')));
    expect(zh.importFailureItemText(corrupted), contains('损坏'));
    expect(zh.importFailureItemText(encrypted), contains('密码'));

    expect(
      en.importFailureItemText(
        const ImportFailureItem(
          fileName: '001.jpg',
          reason: ImportFailureReason.noImages,
        ),
      ),
      isNot(contains('encrypted')),
    );
    expect(
      zh.importFailureItemText(
        const ImportFailureItem(
          fileName: '001.jpg',
          reason: ImportFailureReason.permissionDenied,
        ),
      ),
      contains('重新授权'),
    );
  });

  test('ARC-11：所有 ConnectionFailureKind 在 en / zh 下均完整本地化，无中英混排', () async {
    final en = await load(const Locale('en'));
    final zh = await load(const Locale('zh'));
    final cjk = RegExp('[\u4e00-\u9fa5]');

    for (final kind in ConnectionFailureKind.values) {
      final sample = ConnectionFailure(
        kind,
        host: '192.168.1.10',
        url: 'https://komga.example.com',
        statusCode: 502,
        certificateUnreadable: true,
      );
      final enTitle = en.connectionFailureTitle(sample);
      final zhTitle = zh.connectionFailureTitle(sample);
      expect(enTitle.trim(), isNotEmpty);
      expect(zhTitle.trim(), isNotEmpty);
      expect(cjk.hasMatch(enTitle), isFalse, reason: '英文标题不应含中文 ($kind)');
      expect(cjk.hasMatch(zhTitle), isTrue, reason: '中文标题应含中文 ($kind)');

      final enHint = en.connectionFailureHint(sample);
      final zhHint = zh.connectionFailureHint(sample);
      expect(enHint, isNotNull);
      expect(zhHint, isNotNull);
      expect(cjk.hasMatch(enHint!), isFalse, reason: '英文提示不应含中文 ($kind)');
      expect(cjk.hasMatch(zhHint!), isTrue, reason: '中文提示应含中文 ($kind)');
    }
  });
}
