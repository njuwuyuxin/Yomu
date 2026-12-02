import 'package:yomu/src/data/logging/app_logger.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:yomu/src/data/action_result.dart';
import 'package:yomu/src/data/app_settings.dart';
import 'package:yomu/src/data/prefs_backup.dart';
import 'package:yomu/src/data/reader_prefs.dart';
import 'package:yomu/src/data/shelf_failure.dart';
import 'package:yomu/src/providers/clipboard_provider.dart';
import 'package:yomu/src/providers/download_providers.dart';
import 'package:yomu/src/providers/pinned_series_provider.dart';
import 'package:yomu/src/providers/reader_prefs_provider.dart';
import 'package:yomu/src/providers/settings_provider.dart';

/// 从剪贴板导入设置的密封结果，由 [SettingsBackupController.importFromClipboard] 返回。
sealed class SettingsImportResult {
  const SettingsImportResult();
}

final class SettingsImportSuccess extends SettingsImportResult {
  const SettingsImportSuccess();
}

final class SettingsImportEmptyClipboard extends SettingsImportResult {
  const SettingsImportEmptyClipboard();
}

final class SettingsImportInvalidBackup extends SettingsImportResult {
  const SettingsImportInvalidBackup(this.error);

  final PrefsBackupException error;
}

final class SettingsImportFailed extends SettingsImportResult {
  const SettingsImportFailed(this.failure);

  final ShelfFailure failure;
}

/// 设置备份与原子还原控制器（SET-02 / P1-5）。
///
/// 将多控制器串联读写、剪贴板交互与异常语义翻译统一收口在 Provider 层，
/// 导入前先完整快照旧状态，任何一步持久化失败时回滚已提交部分，绝不留下半新半旧的设置。
final Provider<SettingsBackupController> settingsBackupControllerProvider =
    Provider<SettingsBackupController>(SettingsBackupController.new);

class SettingsBackupController {
  SettingsBackupController(this._ref);

  final Ref _ref;

  /// 导出当前阅读偏好、应用设置与置顶系列的 JSON 字符串。
  Future<String> exportJson() async {
    final backup = PrefsBackup.of(
      reader: _ref.read(readerPrefsProvider),
      settings: await _ref.read(settingsProvider.notifier).loadSnapshot(),
      pinnedSeries: await _ref
          .read(pinnedSeriesControllerProvider)
          .currentIds(),
    );
    return backup.encode();
  }

  /// 导出偏好 JSON 并写入系统剪贴板（统一收口读取与剪贴板异常）。
  Future<ActionResult<void>> exportToClipboard() {
    return guardAction<void>(() async {
      final encoded = await exportJson();
      try {
        await _ref.read(appClipboardProvider).writeText(encoded);
      } on Exception catch (error, stack) {
        AppLogger.instance.error(
          'SettingsBackupController',
          'exportToClipboard clipboard failed',
          error: error,
          stackTrace: stack,
        );
        throw const ClipboardFailure();
      }
    }, tag: 'SettingsBackupController.exportToClipboard');
  }

  /// 从系统剪贴板读取并原子还原备份 JSON，返回穷尽密封结果供 UI 直接展示。
  Future<SettingsImportResult> importFromClipboard() async {
    final String? text;
    try {
      text = await _ref.read(appClipboardProvider).readText();
    } on Exception catch (error, stack) {
      AppLogger.instance.error(
        'SettingsBackupController',
        'importFromClipboard clipboard failed',
        error: error,
        stackTrace: stack,
      );
      return const SettingsImportFailed(ClipboardFailure());
    }
    if (text == null || text.trim().isEmpty) {
      return const SettingsImportEmptyClipboard();
    }
    try {
      await importJson(text);
      return const SettingsImportSuccess();
    } on PrefsBackupException catch (error) {
      return SettingsImportInvalidBackup(error);
    } on ShelfFailure catch (failure) {
      return SettingsImportFailed(failure);
    } on Exception catch (error, stack) {
      AppLogger.instance.error(
        'SettingsBackupController',
        'importFromClipboard failed',
        error: error,
        stackTrace: stack,
      );
      return SettingsImportFailed(mapToShelfFailure(error));
    }
  }

  /// 解析并原子还原备份 JSON；失败时回滚已写入的控制器并重新抛出异常。
  Future<void> importJson(String text) async {
    final backup = PrefsBackup.decode(text);
    final nextPrefs = backup.toReaderPrefs();
    final nextSettings = backup.toAppSettings();
    final nextPinned = backup.pinnedSeries;

    final prevPrefs = _ref.read(readerPrefsProvider);
    final prevSettings = await _ref
        .read(settingsProvider.notifier)
        .loadSnapshot();
    final prevPinned = nextPinned != null
        ? await _ref.read(pinnedSeriesControllerProvider).currentIds()
        : null;

    var appliedPrefs = false;
    var appliedSettings = false;
    try {
      await _ref.read(readerPrefsProvider.notifier).replaceAll(nextPrefs);
      appliedPrefs = true;

      await _ref.read(settingsProvider.notifier).replaceAll(nextSettings);
      appliedSettings = true;

      if (nextPinned != null) {
        await _ref.read(pinnedSeriesControllerProvider).replaceAll(nextPinned);
      }
      _ref.invalidate(downloadPolicyProvider);
    } on Object {
      await _rollback(
        appliedPrefs: appliedPrefs,
        appliedSettings: appliedSettings,
        prevPrefs: prevPrefs,
        prevSettings: prevSettings,
        prevPinned: prevPinned,
      );
      rethrow;
    }
  }

  Future<void> _rollback({
    required bool appliedPrefs,
    required bool appliedSettings,
    required ReaderPrefs prevPrefs,
    required AppSettings prevSettings,
    required List<String>? prevPinned,
  }) async {
    if (appliedSettings) {
      try {
        await _ref.read(settingsProvider.notifier).replaceAll(prevSettings);
      } on Object catch (error) {
        AppLogger.instance.warning(
          'SettingsBackupController',
          'rollback settings failed',
          error: error,
        );
      }
    }
    if (appliedPrefs) {
      try {
        await _ref.read(readerPrefsProvider.notifier).replaceAll(prevPrefs);
      } on Object catch (error) {
        AppLogger.instance.warning(
          'SettingsBackupController',
          'rollback readerPrefs failed',
          error: error,
        );
      }
    }
    if (prevPinned != null && appliedSettings) {
      try {
        await _ref.read(pinnedSeriesControllerProvider).replaceAll(prevPinned);
      } on Object catch (error) {
        AppLogger.instance.warning(
          'SettingsBackupController',
          'rollback pinnedSeries failed',
          error: error,
        );
      }
    }
    _ref.invalidate(downloadPolicyProvider);
  }
}
