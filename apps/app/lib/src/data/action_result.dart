import 'dart:io';

import 'package:drift/drift.dart' show DriftWrappedException;
import 'package:drift/native.dart' show SqliteException;
import 'package:yomu/src/data/logging/app_logger.dart';
import 'package:komga_api/komga_api.dart';
import 'package:yomu/src/data/local/local_comics_storage.dart';
import 'package:yomu/src/data/local/local_failure_mapper.dart';
import 'package:yomu/src/data/logging/log_sanitizer.dart';
import 'package:yomu/src/data/shelf_failure.dart';
import 'package:yomu_local_archive/yomu_local_archive.dart';
import 'package:yomu_platform/yomu_platform.dart';

/// 面向 UI 层的统一命令执行结果（密封类型）。
///
/// 所有经由 Action / Controller 派发的写操作都在边界将底层异常翻译为 [ShelfFailure]
/// 并包裹为 [ActionFailure]，UI 层只做穷尽 `switch`，不再散落裸 `try/catch`。
sealed class ActionResult<T> {
  const ActionResult();

  bool get isSuccess => this is ActionSuccess<T>;
  bool get isCancelled => this is ActionCancelled<T>;
  bool get isFailure => this is ActionFailure<T>;

  T? get valueOrNull => switch (this) {
    ActionSuccess<T>(:final value) => value,
    ActionCancelled<T>() || ActionFailure<T>() => null,
  };

  ShelfFailure? get failureOrNull => switch (this) {
    ActionFailure<T>(:final failure) => failure,
    ActionSuccess<T>() || ActionCancelled<T>() => null,
  };
}

/// 命令执行成功，携带结果值（无返回值命令使用 `ActionSuccess<void>(null)`）。
final class ActionSuccess<T> extends ActionResult<T> {
  const ActionSuccess(this.value);

  final T value;
}

/// 用户主动取消（如取消系统文件选择器），不属于失败，UI 不应弹错误提示。
final class ActionCancelled<T> extends ActionResult<T> {
  const ActionCancelled();
}

/// 命令执行失败，已翻译为 UI 可直接展示的 [ShelfFailure]。
final class ActionFailure<T> extends ActionResult<T> {
  const ActionFailure(this.failure);

  final ShelfFailure failure;
}

/// 将任意已知异常一次性翻译为 [ShelfFailure]，用于数据层与 Action 控制器边界。
ShelfFailure mapToShelfFailure(
  Exception error, {
  ShelfFailure archiveIoFailure = const FileMissingFailure(),
}) {
  if (error is ShelfFailure) return error;
  if (error is DriftWrappedException) {
    final cause = error.cause;
    if (cause is Exception) {
      return mapToShelfFailure(cause, archiveIoFailure: archiveIoFailure);
    }
    return const StorageWriteFailure();
  }
  if (error is SqliteException) {
    return _shelfFailureFromSqlite(error);
  }
  if (error is KomgaError) return shelfFailureOf(error);
  if (error is ArchiveException) {
    return shelfFailureFromArchive(error, ioFailure: archiveIoFailure);
  }
  if (error is ExternalRootException) {
    return shelfFailureFromExternalRoot(error);
  }
  if (error is FileSystemException) {
    return shelfFailureFromFileSystem(error);
  }
  return UnexpectedFailure(LogSanitizer.sanitize(error.toString()));
}

ShelfFailure _shelfFailureFromSqlite(SqliteException error) {
  final code = error.resultCode;
  if (code == 13) return const DiskFullFailure(); // SQLITE_FULL
  if (code == 11 || code == 26) {
    return const CorruptFileFailure(); // SQLITE_CORRUPT / SQLITE_NOTADB
  }
  if (code == 3 || code == 8) {
    return const PermissionDeniedFailure(); // SQLITE_PERM / SQLITE_READONLY
  }
  final lower = error.message.toLowerCase();
  if (lower.contains('database or disk is full') ||
      lower.contains('disk full')) {
    return const DiskFullFailure();
  }
  return const StorageWriteFailure();
}

/// 在控制器边界执行异步命令，统一捕获已知 [Exception] 并映射为 [ActionFailure]。
///
/// 刻意不吞 Dart [Error]（如 `AssertionError`、`TypeError`），确保编程错误在开发与测试期立即暴露。
Future<ActionResult<T>> guardAction<T>(
  Future<T> Function() action, {
  required String tag,
  ShelfFailure archiveIoFailure = const FileMissingFailure(),
}) async {
  try {
    return ActionSuccess<T>(await action());
  } on ShelfFailure catch (failure) {
    return ActionFailure<T>(failure);
  } on Exception catch (error, stack) {
    AppLogger.instance.error(
      tag,
      'Action failed',
      error: error,
      stackTrace: stack,
    );
    return ActionFailure<T>(
      mapToShelfFailure(error, archiveIoFailure: archiveIoFailure),
    );
  }
}
