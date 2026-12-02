import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

/// 剪贴板读写接口（供 Action 控制器收口剪贴板异常与单元测试注入）。
abstract interface class AppClipboard {
  Future<void> writeText(String text);
  Future<String?> readText();
}

/// 基于 Flutter `Clipboard` 的默认实现。
final class SystemAppClipboard implements AppClipboard {
  const SystemAppClipboard();

  @override
  Future<void> writeText(String text) =>
      Clipboard.setData(ClipboardData(text: text));

  @override
  Future<String?> readText() async {
    final data = await Clipboard.getData(Clipboard.kTextPlain);
    return data?.text;
  }
}

/// 全局剪贴板服务 Provider（测试可覆写模拟读写失败或纯内存内容）。
final Provider<AppClipboard> appClipboardProvider = Provider<AppClipboard>(
  (Ref _) => const SystemAppClipboard(),
);
