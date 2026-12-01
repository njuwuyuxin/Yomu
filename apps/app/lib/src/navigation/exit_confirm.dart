import 'package:material_ui/material_ui.dart';
import 'package:yomu/l10n/app_localizations.dart';

/// "再按一次退出程序"的确认窗口。
///
/// 与提示气泡的展示时长同一个值：气泡消失之后再按返回，就当作一次新的第一次返回。
const Duration kExitConfirmWindow = Duration(seconds: 2);

/// 系统返回手势要结束 App 前的二次确认气泡。
///
/// 根页面（各 tab 的顶层）返回一次直接结束进程太容易误触，主流做法是第一次
/// 只提示、窗口内再返回一次才退出；文案与时长在这里只定义一次，
/// 外壳页面与黄金图共用。
SnackBar buildExitConfirmSnackBar(AppLocalizations l10n) => SnackBar(
  key: const Key('exit-confirm-snackbar'),
  content: Text(l10n.exitConfirmHint),
  duration: kExitConfirmWindow,
);

/// 连续两次返回退出的判定（纯逻辑，时钟可注入以便测试）。
final class DoubleBackExit {
  DoubleBackExit({DateTime Function()? clock, this.window = kExitConfirmWindow})
    : _clock = clock ?? DateTime.now;

  /// 两次返回之间的最大间隔。
  final Duration window;

  final DateTime Function() _clock;
  DateTime? _lastPressAt;

  /// 记录一次"将要退出"的返回。
  ///
  /// 返回 `true` 表示本次应立即退出；`false` 表示这是窗口内的第一次返回，
  /// 调用方应该给用户提示。
  bool press() {
    final now = _clock();
    final last = _lastPressAt;
    if (last != null) {
      final elapsed = now.difference(last);
      // 系统时钟被往回拨时 elapsed 为负：当成一次全新的第一次返回，不误退出。
      if (!elapsed.isNegative && elapsed <= window) {
        _lastPressAt = null;
        return true;
      }
    }
    _lastPressAt = now;
    return false;
  }
}
