/// 漫画标题中的卷号/分册正则提取与中文数字解析（供 `comic_title_parser.dart` 复用）。
library;

/// 卷号匹配结果。
typedef VolumeMatch = ({
  String series,
  String number,
  double numberSort,
  bool explicit,
});

/// 判断候选字符串是否为 1900–2099 的四位年份（避免误判为卷号）。
bool looksLikeFourDigitYear(String candidate) {
  if (candidate.length != 4 || candidate.contains('.')) return false;
  final year = int.tryParse(candidate);
  return year != null && year >= 1900 && year <= 2099;
}

/// 剥离前导非卷号元信息括号（如 `[Kmoe]`、`[作者]`）。
String stripLeadingNoiseBrackets(String input) {
  var current = input.trim();
  final leadingPattern = RegExp(r'^(?:\[([^\]]+)\]|\(([^)]+)\))\s*');
  while (true) {
    final m = leadingPattern.firstMatch(current);
    if (m == null) break;
    final inner = (m.group(1) ?? m.group(2) ?? '').trim();
    if (_isPureVolumeBracketInner(inner)) break;
    final rest = current.substring(m.end).trim();
    if (rest.isEmpty) break;
    current = rest;
  }
  return current;
}

/// 剥离尾随非卷号元信息括号（如 `(台版)`、`[完结]`、`(2024)`）。
String stripTrailingNoiseBrackets(String input) {
  var current = input.trim();
  final trailingPattern = RegExp(r'\s*(?:\[([^\]]+)\]|\(([^)]+)\))$');
  while (true) {
    final m = trailingPattern.firstMatch(current);
    if (m == null) break;
    final inner = (m.group(1) ?? m.group(2) ?? '').trim();
    if (_isPureVolumeBracketInner(inner)) break;
    final prefix = current.substring(0, m.start).trim();
    if (prefix.isEmpty) break;
    current = prefix;
  }
  return current;
}

bool _isPureVolumeBracketInner(String inner) {
  if (inner.isEmpty || looksLikeFourDigitYear(inner)) return false;
  return RegExp(
    r'^(?:(?:vol\.?|volume|v|ch\.?|chapter|ep\.?|#)\s*0*\d+(?:\.\d+)?|0*\d{1,3}(?:\.\d+)?|第?\s*0*(?:\d+(?:\.\d+)?|[一二三四五六七八九十百]+)\s*[卷話话集册冊回]?|上|中|下|前篇|后篇|後篇)$',
    caseSensitive: false,
  ).hasMatch(inner);
}

/// 按优先级依次匹配常见中日英卷号与分册格式。
VolumeMatch? extractComicVolumeMatch(String input) {
  VolumeMatch? numericMatch(
    String series,
    String rawNum, {
    required bool explicit,
    bool rejectYear = false,
  }) {
    final numStr = rawNum.trim();
    if (rejectYear && looksLikeFourDigitYear(numStr)) return null;
    final sort = double.tryParse(numStr);
    if (sort == null) return null;
    return (
      series: series,
      number: numStr,
      numberSort: sort,
      explicit: explicit,
    );
  }

  // 1) 明确英文/符号卷号关键字：Vol.01 / Volume 2 / Ch.12 / #3 / EP04
  final latinExplicit = RegExp(
    r'^(.*?)(?<![a-zA-Z])(?:vol\.?|volume|v|ch\.?|chapter|ep\.?|episode|tome|tomo|book|bk\.?|#)\s*0*(\d+(?:\.\d+)?)\b.*$',
    caseSensitive: false,
  ).firstMatch(input);
  if (latinExplicit != null) {
    final hit = numericMatch(
      latinExplicit.group(1) ?? '',
      latinExplicit.group(2)!,
      explicit: true,
    );
    if (hit != null) return hit;
  }

  // 2) 中文/日文：第01卷 / 第十二话 / 第一册
  final cjkDi = RegExp(
    r'^(.*?)\s*第\s*0*(\d+(?:\.\d+)?|[一二三四五六七八九十百]+)\s*[卷話话集册冊回部篇].*$',
  ).firstMatch(input);
  if (cjkDi != null) {
    final parsed = _parseArabicOrCjkNumber(cjkDi.group(2)!);
    if (parsed != null) {
      return (
        series: cjkDi.group(1) ?? '',
        number: parsed.text,
        numberSort: parsed.value,
        explicit: true,
      );
    }
  }

  // 3) 中文/日文反向：卷01 / 卷一 / 01卷 / 12话
  final cjkReverse = RegExp(
    r'^(.*?)\s*(?:[卷話话集册冊]\s*0*(\d+(?:\.\d+)?|[一二三四五六七八九十百]+)|0*(\d+(?:\.\d+)?)\s*[卷話话集册冊回])(?:\s.*|$)',
  ).firstMatch(input);
  if (cjkReverse != null) {
    final parsed = _parseArabicOrCjkNumber(
      cjkReverse.group(2) ?? cjkReverse.group(3) ?? '',
    );
    if (parsed != null && !looksLikeFourDigitYear(parsed.text)) {
      return (
        series: cjkReverse.group(1) ?? '',
        number: parsed.text,
        numberSort: parsed.value,
        explicit: true,
      );
    }
  }

  // 4) 括号内纯卷号：作品名 (01) / 作品名 [02] / 作品名 (Vol.3)
  final bracketVol = RegExp(
    r'^(.*?)\s*[\(\[]\s*(?:vol\.?|v|#|第)?\s*0*(\d+(?:\.\d+)?)\s*[卷話话集册冊回]?\s*[\)\]]$',
    caseSensitive: false,
  ).firstMatch(input);
  if (bracketVol != null) {
    final hit = numericMatch(
      bracketVol.group(1) ?? '',
      bracketVol.group(2)!,
      explicit: false,
      rejectYear: true,
    );
    if (hit != null) return hit;
  }

  // 5) 分隔符 + 末尾数字，或 分隔符 + 数字 + 副标题分隔符（如 "作品名 01 - 序章"）
  final sepNum = RegExp(
    r'^(.+?)[_\s\-·・~～]+0*(\d+(?:\.\d+)?)(?:\s*[-—:：]\s*.+)?$',
  ).firstMatch(input);
  if (sepNum != null) {
    final hit = numericMatch(
      sepNum.group(1) ?? '',
      sepNum.group(2)!,
      explicit: false,
      rejectYear: true,
    );
    if (hit != null) return hit;
  }

  // 6) 纯数字文件名（如 "04"）
  final bareNum = RegExp(r'^0*(\d+(?:\.\d+)?)$').firstMatch(input);
  if (bareNum != null) {
    final hit = numericMatch(
      '',
      bareNum.group(1)!,
      explicit: false,
      rejectYear: true,
    );
    if (hit != null) return hit;
  }

  // 7) CJK 字符紧跟 1~3 位卷号（如 "海贼王01"、"葬送的芙莉莲12"）
  final cjkTightNum = RegExp(
    r'^(.+[\u4E00-\u9FFF\u3040-\u30FF\uAC00-\uD7AF])0*(\d{1,3}(?:\.\d+)?)$',
  ).firstMatch(input);
  if (cjkTightNum != null) {
    final hit = numericMatch(
      cjkTightNum.group(1) ?? '',
      cjkTightNum.group(2)!,
      explicit: false,
    );
    if (hit != null) return hit;
  }

  // 8) 上/中/下/前篇/后篇 分册（要求有分隔符或括号，避免误切 "海上" 等词）
  final partMatch = RegExp(r'^(.+?)(?:\s+|[\(\[])(上|中|下|前篇|后篇|後篇)[\)\]]?$')
      .firstMatch(input);
  if (partMatch != null) {
    final val = switch (partMatch.group(2)!) {
      '上' || '前篇' => 1.0,
      '中' => 2.0,
      '下' || '后篇' || '後篇' => 3.0,
      _ => null,
    };
    if (val != null) {
      return (
        series: partMatch.group(1) ?? '',
        number: '${val.toInt()}',
        numberSort: val,
        explicit: true,
      );
    }
  }

  return null;
}

({String text, double value})? _parseArabicOrCjkNumber(String raw) {
  final trimmed = raw.trim();
  final arabic = double.tryParse(trimmed);
  if (arabic != null) return (text: trimmed, value: arabic);
  final cjk = _parseSimpleCjkInt(trimmed);
  if (cjk != null && cjk > 0) return (text: '$cjk', value: cjk.toDouble());
  return null;
}

int? _parseSimpleCjkInt(String raw) {
  const digits = <String, int>{
    '零': 0,
    '一': 1,
    '二': 2,
    '两': 2,
    '兩': 2,
    '三': 3,
    '四': 4,
    '五': 5,
    '六': 6,
    '七': 7,
    '八': 8,
    '九': 9,
  };
  var total = 0;
  var current = 0;
  for (final ch in raw.split('')) {
    if (digits.containsKey(ch)) {
      current = digits[ch]!;
    } else if (ch == '十') {
      total += (current == 0 ? 1 : current) * 10;
      current = 0;
    } else if (ch == '百') {
      total += (current == 0 ? 1 : current) * 100;
      current = 0;
    } else {
      return null;
    }
  }
  return total + current;
}
