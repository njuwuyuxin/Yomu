import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:path_provider/path_provider.dart';
import 'package:yomu/src/data/logging/log_entry.dart';
import 'package:yomu/src/data/logging/log_sanitizer.dart';
import 'package:yomu/src/data/logging/rolling_file_log_sink.dart';

/// 全局应用日志门面。
///
/// 职责：
/// 1. 作为应用业务代码唯一的日志写入入口，暴露结构化 `debug / info / warning / error / fatal`
///    并在入库前统一经 [LogSanitizer.describeError] 剥离结构化异常中的路径/主机字段；
/// 2. 通过 [installGlobalHooks] 兜底捕获第三方库/框架的 `debugPrint`、`FlutterError.onError` 与
///    `PlatformDispatcher.instance.onError` 并落盘至 [RollingFileLogSink]；
/// 3. 内置防重入标志，杜绝日志回调内部触发二次日志死循环。
class AppLogger {
  AppLogger({RollingFileLogSink? sink, DateTime Function()? clock})
    : _sink = sink ?? RollingFileLogSink(),
      _clock = clock ?? DateTime.now;

  /// 应用级默认日志实例（测试环境可通过 Provider 覆盖为独立实例）。
  static final AppLogger instance = AppLogger();

  RollingFileLogSink _sink;
  final DateTime Function() _clock;

  bool _hooksInstalled = false;
  bool _capturing = false;
  DebugPrintCallback? _originalDebugPrint;
  FlutterExceptionHandler? _originalFlutterOnError;
  bool Function(Object, StackTrace)? _originalPlatformOnError;

  RollingFileLogSink get sink => _sink;

  List<AppLogEntry> get recentEntries => _sink.recentEntries;

  /// 同步运行时已知敏感词（服务器地址/主机名、挂载目录名与共享名），确保落盘前即时脱敏。
  void updateRuntimeSecrets(Iterable<String> secrets) {
    _sink.setExtraSecrets(secrets);
  }

  /// 安装全局日志落盘与异常捕获钩子（幂等，重复调用安全）。
  void installGlobalHooks({
    RollingFileLogSink? sink,
    bool forwardToOriginalConsole = true,
  }) {
    if (sink != null) {
      final previousSecrets = _sink.extraSecrets;
      _sink = sink;
      if (previousSecrets.isNotEmpty) {
        _sink.setExtraSecrets(previousSecrets);
      }
    }
    if (_hooksInstalled) return;
    _hooksInstalled = true;

    _originalDebugPrint = debugPrint;
    debugPrint = (String? message, {int? wrapWidth}) {
      if (forwardToOriginalConsole) {
        _originalDebugPrint?.call(message, wrapWidth: wrapWidth);
      }
      if (message == null || message.isEmpty) return;
      _captureGuarded(() {
        _record(
          _inferLevelFromDebugMessage(message),
          'App',
          message,
          forwardToConsole: false,
        );
      });
    };

    _originalFlutterOnError = FlutterError.onError;
    FlutterError.onError = (FlutterErrorDetails details) {
      _captureGuarded(() {
        _record(
          AppLogLevel.error,
          'FlutterError',
          LogSanitizer.describeError(
            details.exception,
            extraSecrets: _sink.extraSecrets,
          ),
          stackTrace: details.stack?.toString(),
          forwardToConsole: false,
        );
      });
      final previous = _originalFlutterOnError;
      if (previous != null) {
        previous(details);
      } else {
        FlutterError.presentError(details);
      }
    };

    _originalPlatformOnError = PlatformDispatcher.instance.onError;
    PlatformDispatcher.instance.onError = (Object error, StackTrace stack) {
      _captureGuarded(() {
        _record(
          AppLogLevel.fatal,
          'PlatformError',
          LogSanitizer.describeError(error, extraSecrets: _sink.extraSecrets),
          stackTrace: stack.toString(),
          forwardToConsole: false,
        );
      });
      final previous = _originalPlatformOnError;
      if (previous != null) {
        return previous(error, stack);
      }
      return false;
    };

    info('Lifecycle', 'App logger initialized');
  }

  /// 卸载已安装的全局钩子（主要用于单元测试还原全局状态）。
  void uninstallGlobalHooks() {
    if (!_hooksInstalled) return;
    if (_originalDebugPrint != null) {
      debugPrint = _originalDebugPrint!;
    }
    FlutterError.onError = _originalFlutterOnError;
    PlatformDispatcher.instance.onError = _originalPlatformOnError;
    _originalDebugPrint = null;
    _originalFlutterOnError = null;
    _originalPlatformOnError = null;
    _hooksInstalled = false;
  }

  /// 构造默认落盘目录（`<ApplicationSupportDirectory>/logs`）。
  static Future<Directory> defaultLogDirectory() async {
    final base = await getApplicationSupportDirectory();
    return Directory('${base.path}${Platform.pathSeparator}logs');
  }

  void debug(String tag, String message, {Object? error}) =>
      _record(AppLogLevel.debug, tag, message, error: error);

  void info(String tag, String message) =>
      _record(AppLogLevel.info, tag, message);

  void warning(
    String tag,
    String message, {
    Object? error,
    StackTrace? stackTrace,
  }) => _record(
    AppLogLevel.warning,
    tag,
    message,
    error: error,
    stackTrace: stackTrace?.toString(),
  );

  void error(
    String tag,
    String message, {
    Object? error,
    StackTrace? stackTrace,
  }) => _record(
    AppLogLevel.error,
    tag,
    message,
    error: error,
    stackTrace: stackTrace?.toString(),
  );

  void fatal(
    String tag,
    String message, {
    Object? error,
    StackTrace? stackTrace,
  }) => _record(
    AppLogLevel.fatal,
    tag,
    message,
    error: error,
    stackTrace: stackTrace?.toString(),
  );

  Future<void> flush() => _sink.flush();

  Future<String> readCombinedLogs({int maxBytes = 512 * 1024}) =>
      _sink.readCombinedLogs(maxBytes: maxBytes);

  Future<LogStorageSummary> inspectStorage() => _sink.inspectStorage();

  Future<void> clear() => _sink.clear();

  void _record(
    AppLogLevel level,
    String tag,
    String message, {
    Object? error,
    String? stackTrace,
    bool forwardToConsole = true,
  }) {
    final entry = AppLogEntry(
      timestamp: _clock(),
      level: level,
      tag: tag,
      message: message,
      error: error == null
          ? null
          : LogSanitizer.describeError(error, extraSecrets: _sink.extraSecrets),
      stackTrace: stackTrace,
    );
    _sink.append(entry);
    if (forwardToConsole && kDebugMode) {
      final printer = _originalDebugPrint ?? debugPrint;
      _captureGuarded(() => printer(entry.formatLine()));
    }
  }

  void _captureGuarded(void Function() action) {
    if (_capturing) return;
    _capturing = true;
    try {
      action();
    } finally {
      _capturing = false;
    }
  }

  static AppLogLevel _inferLevelFromDebugMessage(String message) {
    final lower = message.toLowerCase();
    if (lower.contains('fatal') || lower.contains('crash')) {
      return AppLogLevel.fatal;
    }
    if (lower.contains('failed') ||
        lower.contains('error') ||
        lower.contains('exception')) {
      return AppLogLevel.error;
    }
    if (lower.contains('warn') || lower.contains('skipped')) {
      return AppLogLevel.warning;
    }
    return AppLogLevel.info;
  }
}
