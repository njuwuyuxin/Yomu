/// 从文件名中提取可能的解压/PDF 密码提示候选（纯 Dart，零外部依赖）。
library;

import 'package:yomu_local_archive/src/comic_title_parser.dart';

const int _maxHintsPerFile = 6;

final RegExp _explicitKeywordPattern = RegExp(
  r'(?:解压密码|解壓密碼|密码|密碼|口令|password|passwd|pwd|pw)\s*[:：=_\-\s]*([A-Za-z0-9@#\$%\^&\*_\-\.!]{2,32})',
  caseSensitive: false,
);

final RegExp _trailingColonPattern = RegExp(
  r'[:：]\s*([A-Za-z0-9@#\$%\^&\*_\-\.!]{3,24})$',
);

final RegExp _bracketTokenPattern = RegExp(
  r'[(\[（【]\s*([A-Za-z0-9_\-]{3,24})\s*[)\]）】]',
);

/// 从漫画归档或 PDF 文件名中按优先级提取候选密码列表（去重，最多 6 个）。
///
/// 仅在无密码打开已经抛出 `ArchiveErrorKind.encryptedArchive` 后才使用，
/// 每个候选均会交由底层加密引擎做密码学校验，误命中不会产生副作用。
List<String> extractFilenamePasswordHints(String rawFileName) {
  final stem = stripKnownComicExtension(rawFileName).trim();
  if (stem.isEmpty) return const <String>[];

  final out = <String>[];
  final seen = <String>{};

  void addCandidate(String? raw) {
    if (out.length >= _maxHintsPerFile || raw == null) return;
    final token = raw.trim();
    if (token.length < 2 || token.length > 32) return;
    if (seen.add(token)) {
      out.add(token);
    }
  }

  // 1) 显式关键字后紧跟的密码（如 "37密码0913.pdf"、"comic_pwd_abc.zip"、"密码：8888"）
  for (final match in _explicitKeywordPattern.allMatches(stem)) {
    addCandidate(match.group(1));
  }

  // 2) 末尾冒号分隔的密码（如 "野兽48：5455.pdf"、"特刊 01：6491.pdf"）
  final colonMatch = _trailingColonPattern.firstMatch(stem);
  if (colonMatch != null) {
    addCandidate(colonMatch.group(1));
  }

  // 3) 括号内的短数字/字母串（如 "野兽52（6491）.pdf"、"Book [pass123].cbz"）
  final bracketMatches = _bracketTokenPattern.allMatches(stem).toList();
  for (final match in bracketMatches.reversed) {
    final token = match.group(1)?.trim() ?? '';
    if (_looksLikeNonPasswordBracketToken(token)) continue;
    addCandidate(token);
  }

  return List<String>.unmodifiable(out);
}

bool _looksLikeNonPasswordBracketToken(String token) {
  final lower = token.toLowerCase();
  if (lower.startsWith('vol') ||
      lower.startsWith('ch') ||
      lower.startsWith('ep') ||
      lower.startsWith('part')) {
    return true;
  }
  // 排除 "1-36" 类章节范围标记，但保留纯数字/字母密码（含 4 位数字如 6491/1924/2034）
  if (RegExp(r'^\d+-\d+$').hasMatch(token)) {
    return true;
  }
  return false;
}
