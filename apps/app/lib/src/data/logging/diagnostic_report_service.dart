import 'dart:convert';
import 'dart:io';

import 'package:path_provider/path_provider.dart';
import 'package:share_plus/share_plus.dart';
import 'package:yomu/src/config/distribution_config.dart';
import 'package:yomu/src/data/logging/app_logger.dart';
import 'package:yomu/src/data/logging/log_entry.dart';
import 'package:yomu/src/data/logging/log_sanitizer.dart';
import 'package:yomu/src/data/shelf_failure.dart';

/// 组装完成的脱敏诊断日志包（既可用于系统分享/邮件附件，也可直接交给未来远程上传器）。
class DiagnosticLogBundle {
  const DiagnosticLogBundle({
    required this.fileName,
    required this.content,
    required this.sizeBytes,
    required this.lineCount,
  });

  final String fileName;
  final String content;
  final int sizeBytes;
  final int lineCount;
}

/// 分享动作的平台回调签名（测试可注入假实现，避免依赖原生通道）。
typedef DiagnosticShareHandler = Future<ShareResult> Function({
  required String filePath,
  required String fileName,
  required String subject,
  required String text,
});

/// 把诊断报告文本写入临时文件并返回完整路径（默认写到系统临时目录）。
typedef DiagnosticFileWriter = Future<String> Function(
  String fileName,
  String content,
);

/// 诊断报告组装与导出服务。
///
/// 导出路径走系统临时目录 + `SharePlus` 文件附件，与 `page_share.dart` 保持一致：
/// Android 邮件客户端通过 `FileProvider` 读取 `content://` URI，附件稳定不丢失；
/// 同时为未来扩展「一键上传」（如 Cloudflare Worker → GitHub 私有仓）保留同一份
/// [DiagnosticLogBundle] 产物契约。
class DiagnosticReportService {
  DiagnosticReportService({
    required AppLogger logger,
    Future<Directory> Function()? tempDirProvider,
    DiagnosticFileWriter? fileWriter,
    DiagnosticShareHandler? shareHandler,
    DateTime Function()? clock,
    String supportEmail = kSupportEmail,
  }) : _logger = logger,
       _tempDirProvider = tempDirProvider ?? getTemporaryDirectory,
       _fileWriter = fileWriter,
       _shareHandler = shareHandler ?? _defaultShareHandler,
       _clock = clock ?? DateTime.now,
       _supportEmail = supportEmail;

  final AppLogger _logger;
  final Future<Directory> Function() _tempDirProvider;
  final DiagnosticFileWriter? _fileWriter;
  final DiagnosticShareHandler _shareHandler;
  final DateTime Function() _clock;
  final String _supportEmail;

  String get supportEmail => _supportEmail;

  /// 生成脱敏后的诊断报告文本包。
  ///
  /// [extraSecrets] 用于把当前已保存服务器 URL/域名等动态敏感信息做二次兜底擦除。
  Future<DiagnosticLogBundle> buildBundle({
    required DiagnosticMetadata metadata,
    Iterable<String> extraSecrets = const <String>[],
    int maxLogBytes = 512 * 1024,
  }) async {
    final rawLogs = await _logger.readCombinedLogs(maxBytes: maxLogBytes);
    final sanitizedLogs = LogSanitizer.sanitize(
      rawLogs,
      extraSecrets: extraSecrets,
    );
    final body = sanitizedLogs.trim().isEmpty
        ? '(no log entries recorded)'
        : sanitizedLogs.trimRight();
    final content = '${metadata.formatHeader()}\n\n$body\n';
    final fileName = _buildFileName(metadata.exportedAt);
    final bytes = utf8.encode(content);
    final lines = content.split('\n').length - 1;
    return DiagnosticLogBundle(
      fileName: fileName,
      content: content,
      sizeBytes: bytes.length,
      lineCount: lines,
    );
  }

  /// 将脱敏诊断包写入临时文件并唤起系统分享面板（支持选邮件附件 / IM / 保存到文件）。
  ///
  /// 临时文件写入失败会保留原始 [FileSystemException]（供上层识别磁盘满/无权限）；
  /// 系统分享组件调起失败则统一翻译为 [ShareFailure]。
  Future<ShareResult> shareBundle({
    required DiagnosticMetadata metadata,
    required String shareSubject,
    required String shareBody,
    Iterable<String> extraSecrets = const <String>[],
  }) async {
    final bundle = await buildBundle(
      metadata: metadata,
      extraSecrets: extraSecrets,
    );
    final filePath = await _writeTempFile(bundle.fileName, bundle.content);
    try {
      return await _shareHandler(
        filePath: filePath,
        fileName: bundle.fileName,
        subject: shareSubject,
        text: shareBody,
      );
    } on ShelfFailure {
      rethrow;
    } on FileSystemException {
      rethrow;
    } on Exception {
      throw const ShareFailure();
    }
  }

  Future<String> _writeTempFile(String fileName, String content) async {
    final writer = _fileWriter;
    if (writer != null) {
      return writer(fileName, content);
    }
    final dir = await _tempDirProvider();
    final file = File('${dir.path}${Platform.pathSeparator}$fileName');
    await file.writeAsString(content, flush: true);
    return file.path;
  }

  DateTime now() => _clock();

  static String _buildFileName(DateTime timestamp) {
    final utc = timestamp.toUtc();
    String pad(int value) => value.toString().padLeft(2, '0');
    final stamp =
        '${utc.year}${pad(utc.month)}${pad(utc.day)}-'
        '${pad(utc.hour)}${pad(utc.minute)}${pad(utc.second)}';
    return 'yomu-diagnostics-$stamp.txt';
  }

  static Future<ShareResult> _defaultShareHandler({
    required String filePath,
    required String fileName,
    required String subject,
    required String text,
  }) => SharePlus.instance.share(
    ShareParams(
      files: <XFile>[XFile(filePath, mimeType: 'text/plain', name: fileName)],
      subject: subject,
      text: text,
      title: fileName,
    ),
  );
}
