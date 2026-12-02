import 'dart:io';

import 'package:drift/native.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:yomu/l10n/app_localizations.dart';
import 'package:yomu/l10n/l10n.dart';
import 'package:yomu/src/data/action_result.dart';
import 'package:yomu/src/data/app_settings.dart';
import 'package:yomu/src/data/prefs_backup.dart';
import 'package:yomu/src/data/progress/progress_database.dart';
import 'package:yomu/src/data/reader_prefs.dart';
import 'package:yomu/src/data/reader_prefs_store.dart';
import 'package:yomu/src/data/settings_store.dart';
import 'package:yomu/src/data/shelf_failure.dart';
import 'package:yomu/src/providers/clipboard_provider.dart';
import 'package:yomu/src/providers/pinned_series_provider.dart';
import 'package:yomu/src/providers/progress_providers.dart';
import 'package:yomu/src/providers/reader_prefs_provider.dart';
import 'package:yomu/src/providers/settings_backup_controller.dart';
import 'package:yomu/src/providers/settings_provider.dart';
import 'package:yomu/src/session/server_store.dart';
import 'package:yomu/src/session/session_controller.dart';
import 'package:yomu/src/widgets/settings_backup_section.dart';
import 'package:yomu_design_system/yomu_design_system.dart';

/// P1-5：设置备份还原原子性测试——任一步骤失败必须把已写入的控制器回滚至旧状态。
void main() {
  test('importJson 在设置写入失败时回滚已修改的 readerPrefs（P1-5）', () async {
    final db = ProgressDatabase(NativeDatabase.memory());
    addTearDown(db.close);

    final prefsStore = InMemoryReaderPrefsStore(
      const ReaderPrefs(global: ReaderConfig(mode: ReaderModeChoice.single)),
    );
    final settingsStore = _FailOnSaveSettingsStore(
      const AppSettings(themeMode: ThemeMode.light),
    );

    final container = ProviderContainer(
      overrides: [
        progressDatabaseProvider.overrideWithValue(db),
        readerPrefsStoreProvider.overrideWithValue(prefsStore),
        settingsStoreProvider.overrideWithValue(settingsStore),
        serverStoreProvider.overrideWithValue(InMemoryServerStore()),
      ],
    );
    addTearDown(container.dispose);

    // 预热初始状态。
    container.read(readerPrefsProvider);
    container.read(settingsProvider);
    await Future<void>.delayed(Duration.zero);

    final incoming = PrefsBackup.of(
      reader: const ReaderPrefs(
        global: ReaderConfig(mode: ReaderModeChoice.vertical),
      ),
      settings: const AppSettings(themeMode: ThemeMode.dark),
      pinnedSeries: const <String>['s-new'],
    ).encode();

    // 触发 settingsStore.update 抛错。
    settingsStore.failNextUpdate = true;
    await expectLater(
      container.read(settingsBackupControllerProvider).importJson(incoming),
      throwsA(isA<StateError>()),
    );

    // readerPrefs 必须已回滚回旧值，绝不留下半新半旧状态。
    expect(
      container.read(readerPrefsProvider).global.mode,
      ReaderModeChoice.single,
    );
    expect(container.read(settingsProvider).themeMode, ThemeMode.light);
    expect(
      await container.read(pinnedSeriesControllerProvider).currentIds(),
      isEmpty,
    );
  });

  test(
    'importJson 成功时完整应用 readerPrefs、settings 与 pinnedSeries（P1-5）',
    () async {
      final db = ProgressDatabase(NativeDatabase.memory());
      addTearDown(db.close);

      final prefsStore = InMemoryReaderPrefsStore(
        const ReaderPrefs(global: ReaderConfig(mode: ReaderModeChoice.single)),
      );
      final settingsStore = InMemorySettingsStore(
        const AppSettings(themeMode: ThemeMode.light),
      );

      final container = ProviderContainer(
        overrides: [
          progressDatabaseProvider.overrideWithValue(db),
          readerPrefsStoreProvider.overrideWithValue(prefsStore),
          settingsStoreProvider.overrideWithValue(settingsStore),
          serverStoreProvider.overrideWithValue(InMemoryServerStore()),
        ],
      );
      addTearDown(container.dispose);

      container.read(readerPrefsProvider);
      container.read(settingsProvider);
      await Future<void>.delayed(Duration.zero);

      final incoming = PrefsBackup.of(
        reader: const ReaderPrefs(
          global: ReaderConfig(mode: ReaderModeChoice.double),
        ),
        settings: const AppSettings(themeMode: ThemeMode.dark, forceEink: true),
        pinnedSeries: const <String>['s-1', 's-2'],
      ).encode();

      await container
          .read(settingsBackupControllerProvider)
          .importJson(incoming);

      expect(
        container.read(readerPrefsProvider).global.mode,
        ReaderModeChoice.double,
      );
      expect(container.read(settingsProvider).themeMode, ThemeMode.dark);
      expect(container.read(settingsProvider).forceEink, isTrue);
      expect(
        await container.read(pinnedSeriesControllerProvider).currentIds(),
        <String>['s-1', 's-2'],
      );
    },
  );

  test('exportToClipboard 与 importFromClipboard 精确区分剪贴板、格式与磁盘满失败', () async {
    final db = ProgressDatabase(NativeDatabase.memory());
    addTearDown(db.close);

    final prefsStore = InMemoryReaderPrefsStore(
      const ReaderPrefs(global: ReaderConfig(mode: ReaderModeChoice.single)),
    );
    final settingsStore = _FailOnSaveSettingsStore(
      const AppSettings(themeMode: ThemeMode.light),
    );
    final clipboard = _FakeClipboard();

    final container = ProviderContainer(
      overrides: <Override>[
        progressDatabaseProvider.overrideWithValue(db),
        readerPrefsStoreProvider.overrideWithValue(prefsStore),
        settingsStoreProvider.overrideWithValue(settingsStore),
        serverStoreProvider.overrideWithValue(InMemoryServerStore()),
        appClipboardProvider.overrideWithValue(clipboard),
      ],
    );
    addTearDown(container.dispose);

    container.read(readerPrefsProvider);
    container.read(settingsProvider);
    await Future<void>.delayed(Duration.zero);

    final controller = container.read(settingsBackupControllerProvider);

    // 1. 导出写入剪贴板失败 → ClipboardFailure。
    clipboard.failWrite = true;
    final exportFail = await controller.exportToClipboard();
    expect(exportFail, isA<ActionFailure<void>>());
    expect(exportFail.failureOrNull, isA<ClipboardFailure>());
    clipboard.failWrite = false;

    // 2. 导出成功写入剪贴板。
    final exportOk = await controller.exportToClipboard();
    expect(exportOk, isA<ActionSuccess<void>>());
    expect(clipboard.text, isNotEmpty);

    // 3. 导入读取剪贴板失败 → ClipboardFailure。
    clipboard.failRead = true;
    final readFail = await controller.importFromClipboard();
    expect(readFail, isA<SettingsImportFailed>());
    expect((readFail as SettingsImportFailed).failure, isA<ClipboardFailure>());
    clipboard.failRead = false;

    // 4. 空剪贴板 → SettingsImportEmptyClipboard。
    clipboard.text = '   ';
    expect(
      await controller.importFromClipboard(),
      isA<SettingsImportEmptyClipboard>(),
    );

    // 5. 非法 JSON → SettingsImportInvalidBackup。
    clipboard.text = '{not json';
    final invalid = await controller.importFromClipboard();
    expect(invalid, isA<SettingsImportInvalidBackup>());
    expect(
      (invalid as SettingsImportInvalidBackup).error.kind,
      PrefsBackupErrorKind.invalidJson,
    );

    // 6. 还原落盘遇到磁盘满 → DiskFullFailure 并回滚 readerPrefs。
    clipboard.text = PrefsBackup.of(
      reader: const ReaderPrefs(
        global: ReaderConfig(mode: ReaderModeChoice.vertical),
      ),
      settings: const AppSettings(themeMode: ThemeMode.dark),
    ).encode();
    settingsStore.nextException = const FileSystemException(
      'write failed',
      '/prefs.json',
      OSError('No space left on device', 28),
    );
    final diskFull = await controller.importFromClipboard();
    expect(diskFull, isA<SettingsImportFailed>());
    expect((diskFull as SettingsImportFailed).failure, isA<DiskFullFailure>());
    expect(
      container.read(readerPrefsProvider).global.mode,
      ReaderModeChoice.single,
    );
  });

  testWidgets('SettingsBackupSection 对剪贴板失败和磁盘满展示精确文案', (
    WidgetTester tester,
  ) async {
    final db = ProgressDatabase(NativeDatabase.memory());
    addTearDown(db.close);

    final settingsStore = _FailOnSaveSettingsStore(
      const AppSettings(themeMode: ThemeMode.light),
    );
    final clipboard = _FakeClipboard()..failWrite = true;

    await tester.pumpWidget(
      ProviderScope(
        overrides: <Override>[
          progressDatabaseProvider.overrideWithValue(db),
          readerPrefsStoreProvider.overrideWithValue(
            InMemoryReaderPrefsStore(),
          ),
          settingsStoreProvider.overrideWithValue(settingsStore),
          serverStoreProvider.overrideWithValue(InMemoryServerStore()),
          appClipboardProvider.overrideWithValue(clipboard),
        ],
        child: MaterialApp(
          locale: const Locale('en'),
          localizationsDelegates: appLocalizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          theme: AppTheme.light(),
          home: const Scaffold(body: SettingsBackupSection()),
        ),
      ),
    );
    await tester.pumpAndSettle();

    // 导出剪贴板失败 → 明确提示无法访问剪贴板。
    await tester.tap(find.byKey(const Key('settings-export-prefs')));
    await tester.pumpAndSettle();
    expect(find.text("Couldn't access the clipboard"), findsOneWidget);
    expect(find.text('Failed to load'), findsNothing);

    // 导入落盘磁盘满 → 明确提示 Storage is full。
    clipboard
      ..failWrite = false
      ..text = PrefsBackup.of(
        reader: const ReaderPrefs(),
        settings: const AppSettings(themeMode: ThemeMode.dark),
      ).encode();
    settingsStore.nextException = const FileSystemException(
      'write failed',
      '/prefs.json',
      OSError('No space left on device', 28),
    );

    await tester.tap(find.byKey(const Key('settings-import-prefs')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('settings-import-ok')));
    await tester.pumpAndSettle();
    expect(find.text('Storage is full'), findsOneWidget);
  });
}

final class _FakeClipboard implements AppClipboard {
  String? text;
  bool failRead = false;
  bool failWrite = false;

  @override
  Future<String?> readText() async {
    if (failRead) throw PlatformException(code: 'clipboard_read_failed');
    return text;
  }

  @override
  Future<void> writeText(String value) async {
    if (failWrite) throw PlatformException(code: 'clipboard_write_failed');
    text = value;
  }
}

final class _FailOnSaveSettingsStore extends InMemorySettingsStore {
  _FailOnSaveSettingsStore(super.initial);

  bool failNextUpdate = false;
  Exception? nextException;

  @override
  Future<void> update(AppSettings Function(AppSettings current) mutate) async {
    if (nextException != null) {
      final error = nextException!;
      nextException = null;
      throw error;
    }
    if (failNextUpdate) {
      failNextUpdate = false;
      throw StateError('simulated disk full');
    }
    return super.update(mutate);
  }
}
