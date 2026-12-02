import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:yomu/src/data/logging/app_logger.dart';
import 'package:yomu/src/data/update/app_update_failure.dart';

/// 轻量文本响应快照（含可选 `ETag` 与 GitHub 限流剩余次数）。
class UpdateHttpTextResponse {
  const UpdateHttpTextResponse({
    required this.statusCode,
    required this.body,
    this.etag,
    this.rateLimitRemaining,
  });

  final int statusCode;
  final String body;
  final String? etag;
  final int? rateLimitRemaining;
}

/// 自更新专用 HTTP 传输助手：零第三方依赖，直接封装 `dart:io` 的 [HttpClient]。
class UpdateHttpTransport {
  UpdateHttpTransport({
    HttpClient Function()? httpClientFactory,
    this.requestTimeout = const Duration(seconds: 12),
    this.downloadTimeout = const Duration(minutes: 5),
  }) : _httpClientFactory = httpClientFactory ?? HttpClient.new;

  final HttpClient Function() _httpClientFactory;
  final Duration requestTimeout;
  final Duration downloadTimeout;

  Future<UpdateHttpTextResponse> getText(
    Uri uri, {
    Map<String, String> headers = const <String, String>{},
  }) async {
    final client = _httpClientFactory()..connectionTimeout = requestTimeout;
    try {
      final request = await client.getUrl(uri).timeout(requestTimeout);
      request.headers.set(HttpHeaders.userAgentHeader, 'Yomu-App');
      headers.forEach(request.headers.set);
      final response = await request.close().timeout(requestTimeout);
      final body = await response
          .transform(utf8.decoder)
          .join()
          .timeout(requestTimeout);
      final remaining = int.tryParse(
        response.headers.value('x-ratelimit-remaining') ?? '',
      );
      return UpdateHttpTextResponse(
        statusCode: response.statusCode,
        body: body,
        etag: response.headers.value(HttpHeaders.etagHeader),
        rateLimitRemaining: remaining,
      );
    } on TimeoutException catch (error) {
      throw AppUpdateFailure(
        AppUpdateFailureKind.network,
        detail: error.message,
      );
    } on IOException catch (error) {
      throw AppUpdateFailure(AppUpdateFailureKind.network, detail: '$error');
    } finally {
      client.close(force: true);
    }
  }

  /// 流式下载文件至 [targetFile]，支持实时进度与中断清理。
  Future<void> downloadToFile(
    Uri uri,
    File targetFile, {
    int? fallbackSizeBytes,
    required void Function(int receivedBytes, int totalBytes) onProgress,
    required bool Function() isCancelled,
  }) async {
    final client = _httpClientFactory()..connectionTimeout = requestTimeout;
    IOSink? sink;
    try {
      final request = await client.getUrl(uri).timeout(requestTimeout);
      request.headers.set(HttpHeaders.userAgentHeader, 'Yomu-App');
      final response = await request.close().timeout(requestTimeout);
      if (response.statusCode != HttpStatus.ok) {
        throw AppUpdateFailure(
          AppUpdateFailureKind.network,
          detail: 'HTTP ${response.statusCode}',
        );
      }

      final total = response.contentLength > 0
          ? response.contentLength
          : (fallbackSizeBytes ?? -1);
      sink = targetFile.openWrite();
      var received = 0;

      await for (final chunk in response.timeout(downloadTimeout)) {
        if (isCancelled()) {
          throw const AppUpdateFailure(AppUpdateFailureKind.cancelled);
        }
        sink.add(chunk);
        received += chunk.length;
        onProgress(received, total);
      }
      await sink.flush();
      await sink.close();
      sink = null;
    } on AppUpdateFailure {
      await _closeAndDelete(sink, targetFile);
      rethrow;
    } on TimeoutException catch (error) {
      await _closeAndDelete(sink, targetFile);
      throw AppUpdateFailure(
        AppUpdateFailureKind.network,
        detail: error.message,
      );
    } on IOException catch (error) {
      await _closeAndDelete(sink, targetFile);
      throw AppUpdateFailure(AppUpdateFailureKind.network, detail: '$error');
    } finally {
      client.close(force: true);
    }
  }

  Future<void> _closeAndDelete(IOSink? sink, File file) async {
    if (sink != null) {
      try {
        await sink.close();
      } on IOException catch (error) {
        AppLogger.instance.warning(
          'UpdateHttpTransport',
          'close sink failed',
          error: error,
        );
      }
    }
    try {
      if (file.existsSync()) await file.delete();
    } on IOException catch (error) {
      AppLogger.instance.warning(
        'UpdateHttpTransport',
        'delete temp file failed',
        error: error,
      );
    }
  }
}
