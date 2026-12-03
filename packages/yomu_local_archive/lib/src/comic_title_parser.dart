/// 漫画文件名与 EPUB/OPF 标题清洗、卷号识别与规范化匹配键工具（纯 Dart，零外部依赖）。
library;

import 'package:yomu_local_archive/src/comic_volume_extractor.dart';

/// 解析单条标题/文件名后得到的结构化系列名与卷号。
final class ParsedComicTitle {
  const ParsedComicTitle({
    required this.seriesTitle,
    required this.bookTitle,
    required this.number,
    required this.numberSort,
    required this.hasVolumeToken,
    required this.hasExplicitVolume,
  });

  /// 剥离卷号与杂项标签后的系列名；若原串本身仅含卷号（如 `Vol.1`、`04`），则为空串。
  final String seriesTitle;

  /// 清理扩展名与外层压制组标签后的书名。
  final String bookTitle;

  /// 规范化卷号字符串（如 `'1'`、`'12.5'`；无卷号时为空串）。
  final String number;

  /// 用于系列内升/降序排序的数值卷号（无卷号时为 `0`）。
  final double numberSort;

  /// 是否识别到了卷/话/上中下等分册标记。
  final bool hasVolumeToken;

  /// 是否命中了带明确关键字的卷号标记（如 `Vol.1`、`第01卷`、`卷01`），区别于末尾裸数字。
  final bool hasExplicitVolume;
}

const Set<String> _knownComicExts = <String>{
  'cbz',
  'zip',
  'epub',
  'cbt',
  'tar',
  'pdf',
  'cbr',
  'rar',
  'cb7',
  '7z',
  'mobi',
  'azw',
  'prc',
};

const Set<String> _genericFolderNames = <String>{
  'download',
  'downloads',
  'comic',
  'comics',
  'manga',
  'mangas',
  'book',
  'books',
  'ebook',
  'ebooks',
  'epub',
  'epubs',
  'cbz',
  'cbr',
  'cb7',
  'pdf',
  'pdfs',
  'mobi',
  'azw',
  'azw3',
  'prc',
  'file',
  'files',
  'document',
  'documents',
  'yomu',
  'local',
  'import',
  'imports',
  'imported',
  'inbox',
  'unsorted',
  'misc',
  'other',
  'others',
  'temp',
  'tmp',
  'new',
  'all',
  'read',
  'unread',
  'downloaded',
  '下载',
  '下載',
  '漫画',
  '漫畫',
  '电子书',
  '電子書',
  '书库',
  '書庫',
  '未整理',
  '待整理',
  '未分类',
  '未分類',
  '合集',
  '压缩包',
  '壓縮包',
  '单行本',
  '單行本',
  '全部',
  '新下载',
  '网盘',
  '網盤',
  '百度网盘',
  '夸克网盘',
  '阿里云盘',
};

/// 将全角 ASCII 字符与全角空格转换为半角，便于正则统一识别。
String normalizeFullWidthAscii(String input) {
  final out = StringBuffer();
  for (final code in input.codeUnits) {
    if (code == 0x3000) {
      out.writeCharCode(0x20);
    } else if (code >= 0xFF01 && code <= 0xFF5E) {
      out.writeCharCode(code - 0xFEE0);
    } else {
      out.writeCharCode(code);
    }
  }
  return out.toString();
}

/// 剥离已知漫画归档扩展名（避免误截断 `Vol.1`、`Dr. Stone` 中的点号）。
String stripKnownComicExtension(String raw) {
  final lastSeg = raw.replaceAll(r'\', '/').split('/').last.trim();
  final dot = lastSeg.lastIndexOf('.');
  if (dot <= 0 || dot >= lastSeg.length - 1) return lastSeg;
  final ext = lastSeg.substring(dot + 1).toLowerCase();
  if (_knownComicExts.contains(ext)) {
    return lastSeg.substring(0, dot).trim();
  }
  return lastSeg;
}

/// 从文件名或 EPUB `dc:title` 中提取规范化系列名、书名与卷号。
ParsedComicTitle parseComicTitleAndVolume(String raw) {
  final stem = stripKnownComicExtension(raw);
  final normalized = normalizeFullWidthAscii(stem)
      .replaceAll('【', '[')
      .replaceAll('】', ']')
      .replaceAll('［', '[')
      .replaceAll('］', ']')
      .replaceAll('（', '(')
      .replaceAll('）', ')')
      .replaceAll(RegExp(r'\s+'), ' ')
      .trim();

  final withoutLeading = stripLeadingNoiseBrackets(normalized);
  final bookTitle = withoutLeading.isEmpty ? stem : withoutLeading;
  final working = stripTrailingNoiseBrackets(bookTitle);

  final extracted = extractComicVolumeMatch(working);
  if (extracted != null) {
    return ParsedComicTitle(
      seriesTitle: _cleanSeriesFragment(extracted.series),
      bookTitle: bookTitle,
      number: extracted.number,
      numberSort: extracted.numberSort,
      hasVolumeToken: true,
      hasExplicitVolume: extracted.explicit,
    );
  }

  return ParsedComicTitle(
    seriesTitle: _cleanSeriesFragment(working),
    bookTitle: bookTitle,
    number: '',
    numberSort: 0,
    hasVolumeToken: false,
    hasExplicitVolume: false,
  );
}

/// 判断目录名是否为通用杂项容器（如 `Downloads`、`漫画`、`2025`、`Vol.1`），不应强行当成系列名。
bool isGenericComicFolderName(String raw) {
  final trimmed = normalizeFullWidthAscii(raw).trim();
  if (trimmed.isEmpty) return true;
  if (_genericFolderNames.contains(trimmed.toLowerCase())) return true;
  if (looksLikeFourDigitYear(trimmed)) return true;
  if (RegExp(r'^\d{1,3}$').hasMatch(trimmed)) return true;
  final parsed = parseComicTitleAndVolume(trimmed);
  return parsed.hasVolumeToken && parsed.seriesTitle.isEmpty;
}

/// 生成用于同类系列归并匹配的规范化键（剥离卷号、杂项标签、冠词与标点空白）。
String canonicalSeriesMatchKey(String raw) {
  final parsed = parseComicTitleAndVolume(raw);
  final base = parsed.seriesTitle.isNotEmpty
      ? parsed.seriesTitle
      : parsed.bookTitle;
  return canonicalKeyFromCleanTitle(base);
}

/// 对已剥离卷号的标题文本生成紧凑匹配键。
String canonicalKeyFromCleanTitle(String raw) {
  var s = normalizeFullWidthAscii(raw).trim().toLowerCase();
  for (final prefix in const <String>['the ', 'a ', 'an ']) {
    if (s.startsWith(prefix) && s.length > prefix.length) {
      s = s.substring(prefix.length).trimLeft();
      break;
    }
  }
  return s.replaceAll(
    RegExp(r'''[\s\-_.:：!！?？,，。·・~～'"「」『』《》〈〉/\\&+()\[\]{}]+'''),
    '',
  );
}

String _cleanSeriesFragment(String raw) {
  final stripped = stripTrailingNoiseBrackets(
    raw.replaceAll(RegExp(r'[-_.:：~～·・,\s]+$'), '').trim(),
  );
  return stripped.replaceAll(RegExp(r'[-_.:：~～·・,\s]+$'), '').trim();
}
