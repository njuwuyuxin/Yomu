import 'dart:typed_data';

import 'package:yomu_domain/yomu_domain.dart';
import 'package:yomu_local_archive/src/archive_errors.dart';
import 'package:yomu_local_archive/src/mobi_binary.dart';

/// MOBI 头部中用 `0xFFFFFFFF` 表示“不存在的索引”。
const int mobiNoIndex = 0xFFFFFFFF;

/// 解析出的 MOBI 头与 EXTH 元数据（与页表无关，封面页号由读取器回填）。
final class MobiHeader {
  const MobiHeader({
    required this.textRecordCount,
    required this.firstImageIndex,
    required this.coverOffset,
    required this.thumbOffset,
    required this.title,
    required this.authors,
    required this.publisher,
    required this.summary,
    required this.tags,
    required this.releaseDate,
    required this.readingDirection,
  });

  final int textRecordCount;

  /// 首个图片记录号；缺失时为 [mobiNoIndex]。
  final int firstImageIndex;

  /// EXTH 201：封面相对首个图片记录的偏移。
  final int? coverOffset;

  /// EXTH 202：缩略图相对首个图片记录的偏移。
  final int? thumbOffset;

  final String? title;
  final List<String> authors;
  final String? publisher;
  final String? summary;
  final List<String> tags;
  final DateTime? releaseDate;
  final ReadingDirection readingDirection;
}

/// 解析记录 0 的 PalmDOC + MOBI 头与 EXTH；DRM 或结构损坏时抛出 [ArchiveException]。
MobiHeader parseMobiHeader(Uint8List record0) {
  if (record0.length < 24) {
    throw const ArchiveException(
      ArchiveErrorKind.corruptedArchive,
      'MOBI header record is truncated',
    );
  }
  if (!mobiAsciiEquals(record0, 16, 'MOBI')) {
    throw const ArchiveException(
      ArchiveErrorKind.corruptedArchive,
      'Missing MOBI header identifier',
    );
  }

  final encryption = mobiU16(record0, 12);
  if (encryption != 0) {
    throw ArchiveException(
      ArchiveErrorKind.unsupportedContainer,
      'DRM-protected MOBI is not supported (encryption=$encryption)',
    );
  }

  final textEncoding = mobiU32Or(record0, 28, 65001);
  final textRecordCount = mobiU16(record0, 8);
  final headerLength = mobiU32Or(record0, 20, 0);
  final exth = _parseExth(record0, 16 + headerLength, textEncoding);

  return MobiHeader(
    textRecordCount: textRecordCount,
    firstImageIndex: mobiU32Or(record0, 0x6c, mobiNoIndex),
    coverOffset: exth.firstInt(201),
    thumbOffset: exth.firstInt(202),
    title: _firstNonEmpty(<String?>[
      exth.firstString(503),
      _fullName(record0, textEncoding),
    ]),
    authors: exth.strings(100),
    publisher: exth.firstString(101),
    summary: exth.firstString(103),
    tags: _splitSubjects(exth.strings(105)),
    releaseDate: _parseReleaseDate(exth.firstString(106)),
    readingDirection: _readingDirection(exth),
  );
}

/// 读取 EXTH 元数据；缺失、截断或畸形时返回空表而不是让整本书打不开。
final class _MobiExth {
  const _MobiExth(this._records, this._encoding);

  static const _MobiExth empty = _MobiExth(<int, List<Uint8List>>{}, 65001);

  final Map<int, List<Uint8List>> _records;
  final int _encoding;

  String? firstString(int type) {
    final values = _records[type];
    if (values == null) return null;
    for (final bytes in values) {
      final text = trimMobiNulls(decodeMobiText(bytes, _encoding)).trim();
      if (text.isNotEmpty) return text;
    }
    return null;
  }

  int? firstInt(int type) {
    final values = _records[type];
    if (values == null || values.isEmpty) return null;
    final bytes = values.first;
    if (bytes.length < 4) return null;
    return mobiU32(bytes, 0);
  }

  List<String> strings(int type) {
    final values = _records[type];
    if (values == null) return const <String>[];
    final seen = <String>{};
    final out = <String>[];
    for (final bytes in values) {
      final text = trimMobiNulls(decodeMobiText(bytes, _encoding)).trim();
      if (text.isNotEmpty && seen.add(text)) out.add(text);
    }
    return out;
  }
}

_MobiExth _parseExth(Uint8List record0, int offset, int textEncoding) {
  if (offset <= 0 || offset + 12 > record0.length) return _MobiExth.empty;
  if (!mobiAsciiEquals(record0, offset, 'EXTH')) return _MobiExth.empty;

  final headerLength = mobiU32(record0, offset + 4);
  final count = mobiU32(record0, offset + 8);
  if (headerLength < 12) return _MobiExth.empty;

  var end = offset + headerLength;
  if (end > record0.length) end = record0.length;

  final records = <int, List<Uint8List>>{};
  var pos = offset + 12;
  for (var i = 0; i < count && pos + 8 <= end; i++) {
    final type = mobiU32(record0, pos);
    final length = mobiU32(record0, pos + 4);
    if (length < 8 || pos + length > end) break;
    records
        .putIfAbsent(type, () => <Uint8List>[])
        .add(Uint8List.sublistView(record0, pos + 8, pos + length));
    pos += length;
  }
  return _MobiExth(records, textEncoding);
}

String? _fullName(Uint8List record0, int textEncoding) {
  if (record0.length < 0x5c) return null;
  final offset = mobiU32(record0, 0x54);
  final length = mobiU32(record0, 0x58);
  if (length <= 0 || offset < 0 || offset + length > record0.length) {
    return null;
  }
  final text = decodeMobiText(
    Uint8List.sublistView(record0, offset, offset + length),
    textEncoding,
  );
  final trimmed = trimMobiNulls(text).trim();
  return trimmed.isEmpty ? null : trimmed;
}

ReadingDirection _readingDirection(_MobiExth exth) {
  final progression = exth.firstString(527)?.toLowerCase();
  if (progression == 'rtl') return ReadingDirection.rightToLeft;
  if (progression == 'ltr') return ReadingDirection.leftToRight;
  final writingMode = exth.firstString(525)?.toLowerCase();
  if (writingMode != null) {
    if (writingMode.endsWith('-rl') || writingMode == 'vertical-rl') {
      return ReadingDirection.rightToLeft;
    }
    if (writingMode.endsWith('-lr') || writingMode == 'vertical-lr') {
      return ReadingDirection.leftToRight;
    }
  }
  return ReadingDirection.unknown;
}

List<String> _splitSubjects(List<String> raw) {
  final seen = <String>{};
  final out = <String>[];
  for (final item in raw) {
    for (final part in item.split(RegExp('[,;]'))) {
      final trimmed = part.trim();
      if (trimmed.isNotEmpty && seen.add(trimmed)) out.add(trimmed);
    }
  }
  return out;
}

DateTime? _parseReleaseDate(String? raw) {
  if (raw == null) return null;
  final match = RegExp(r'^(\d{4})-(\d{2})-(\d{2})').firstMatch(raw.trim());
  if (match == null) return null;
  final year = int.tryParse(match.group(1)!);
  final month = int.tryParse(match.group(2)!);
  final day = int.tryParse(match.group(3)!);
  if (year == null ||
      month == null ||
      day == null ||
      year < 1900 ||
      year > 2200 ||
      month < 1 ||
      month > 12 ||
      day < 1 ||
      day > 31) {
    return null;
  }
  return DateTime.utc(year, month, day);
}

String? _firstNonEmpty(List<String?> candidates) {
  for (final candidate in candidates) {
    if (candidate != null && candidate.trim().isNotEmpty) {
      return candidate.trim();
    }
  }
  return null;
}
