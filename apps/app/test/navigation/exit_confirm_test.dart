import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:yomu/l10n/app_localizations_en.dart';
import 'package:yomu/src/navigation/exit_confirm.dart';

/// 系统返回两次才退出 App 的判定与提示气泡（本机书架目录模式的上级返回
/// 由 `local_folder_tree_back_test.dart` 覆盖，根壳行为由 `app_smoke_test.dart` 覆盖）。
void main() {
  test('第一次返回只提示，窗口内第二次才退出', () {
    var now = DateTime(2026, 12, 1, 20);
    final guard = DoubleBackExit(clock: () => now);

    expect(guard.press(), isFalse, reason: '第一次返回不能直接退出');
    now = now.add(const Duration(milliseconds: 800));
    expect(guard.press(), isTrue);
  });

  test('窗口边界：正好等于窗口仍算同一轮，超过就重新计时', () {
    var now = DateTime(2026, 12, 1, 20);
    final guard = DoubleBackExit(
      clock: () => now,
      window: const Duration(seconds: 2),
    );

    expect(guard.press(), isFalse);
    now = now.add(const Duration(seconds: 2));
    expect(guard.press(), isTrue, reason: '恰好两秒仍在确认窗口内');

    // 退出判定之后状态清空：下一次按下重新开始一轮。
    now = now.add(const Duration(seconds: 1));
    expect(guard.press(), isFalse);
    now = now.add(const Duration(seconds: 2, milliseconds: 1));
    expect(guard.press(), isFalse, reason: '超出窗口后不能误退出');
    now = now.add(const Duration(milliseconds: 500));
    expect(guard.press(), isTrue);
  });

  test('系统时钟被往回拨时，不把新的第一次返回当成窗口内的第二次', () {
    var now = DateTime(2026, 12, 1, 20);
    final guard = DoubleBackExit(clock: () => now);

    expect(guard.press(), isFalse);
    now = now.subtract(const Duration(minutes: 5));
    expect(guard.press(), isFalse);
    now = now.add(const Duration(milliseconds: 300));
    expect(guard.press(), isTrue, reason: '回拨后重新计时，第二次仍可退出');
  });

  test('提示气泡的文案与展示时长跟确认窗口一致', () {
    final snackBar = buildExitConfirmSnackBar(AppLocalizationsEn());

    expect(snackBar.key, const Key('exit-confirm-snackbar'));
    expect(snackBar.duration, kExitConfirmWindow);
    expect((snackBar.content as Text).data, 'Press back again to exit');
  });
}
