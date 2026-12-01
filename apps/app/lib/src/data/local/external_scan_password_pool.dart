import 'package:yomu/src/data/local/external_byte_source.dart';
import 'package:yomu_local_archive/yomu_local_archive.dart';
import 'package:yomu_platform/yomu_platform.dart';

const int _maxPasswordHintsPerDir = 12;

/// 单次外部目录扫描期间的密码候选池：汇总常用密码词典、同目录文件名提示与已解锁密码。
final class ExternalScanPasswordPool {
  ExternalScanPasswordPool._({
    required List<String> commonPasswords,
    required Map<String, List<String>> dirHints,
  }) : _commonPasswords = commonPasswords,
       _dirHints = dirHints;

  factory ExternalScanPasswordPool.fromEntries(
    List<ExternalTreeEntry> archiveEntries, {
    List<String> commonPasswords = const <String>[],
  }) {
    final byDir = <String, List<String>>{};
    for (final entry in archiveEntries) {
      final hints = extractFilenamePasswordHints(entry.name);
      if (hints.isEmpty) continue;
      final dirKey = externalParentDirKey(entry.relativePath);
      final bucket = byDir.putIfAbsent(dirKey, () => <String>[]);
      for (final hint in hints) {
        if (bucket.length >= _maxPasswordHintsPerDir) break;
        if (!bucket.contains(hint)) bucket.add(hint);
      }
    }
    return ExternalScanPasswordPool._(
      commonPasswords: commonPasswords,
      dirHints: byDir,
    );
  }

  final List<String> _commonPasswords;
  final Map<String, List<String>> _dirHints;
  final Map<String, List<String>> _dirUnlocked = <String, List<String>>{};
  final List<String> _scanUnlocked = <String>[];

  /// 按优先级生成当前条目的去重候选密码：本文件名提示 → 同目录已解锁 → 词典 → 同目录提示 → 跨目录已解锁。
  List<String> candidatesFor({
    required String fileName,
    required String dirKey,
    String? savedBookPassword,
  }) {
    final seen = <String>{};
    final out = <String>[];
    void addAll(Iterable<String>? items) {
      if (items == null) return;
      for (final pwd in items) {
        if (pwd.isNotEmpty && seen.add(pwd)) {
          out.add(pwd);
        }
      }
    }

    if (savedBookPassword != null &&
        savedBookPassword.isNotEmpty &&
        seen.add(savedBookPassword)) {
      out.add(savedBookPassword);
    }
    addAll(extractFilenamePasswordHints(fileName));
    addAll(_dirUnlocked[dirKey]);
    addAll(_commonPasswords);
    addAll(_dirHints[dirKey]);
    addAll(_scanUnlocked);
    return out;
  }

  /// 记录本次扫描中成功解锁的密码，供同目录及后续相邻子目录文件复用。
  void recordUnlocked(String password, {required String dirKey}) {
    if (password.isEmpty) return;
    final dirBucket = _dirUnlocked.putIfAbsent(dirKey, () => <String>[]);
    dirBucket
      ..remove(password)
      ..insert(0, password);
    if (dirBucket.length > _maxPasswordHintsPerDir) {
      dirBucket.removeLast();
    }
    _scanUnlocked
      ..remove(password)
      ..insert(0, password);
    if (_scanUnlocked.length > _maxPasswordHintsPerDir) {
      _scanUnlocked.removeLast();
    }
  }
}
