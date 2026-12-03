import 'dart:convert';
import 'dart:typed_data';

/// 测试专用的纯内存 MOBI（PalmDB + PalmDOC + MOBI 头 + EXTH + 图片记录）构造器。
///
/// 生成结构与真实 `BOOKMOBI` 文件一致：PalmDB 记录表给出每条记录的偏移，
/// 图片记录一条一图且不参与 PalmDOC 压缩；`coverOffset` / `thumbOffset`
/// 是相对“首个图片记录”的 EXTH 201 / 202 偏移。
Uint8List buildTestMobi({
  String fullName = 'Test Manga Vol.01',
  String? exthTitle = 'Test Manga Vol.01',
  List<String> authors = const <String>[],
  String? publisher,
  String? description,
  List<String> subjects = const <String>[],
  String? pageProgression,
  String? writingMode,
  List<Uint8List> images = const <Uint8List>[],
  int? coverOffset,
  int? thumbOffset,
  int? firstImageIndexOverride,
  int encryption = 0,
  String? textHtml = '<html><body><p>mobi</p></body></html>',
  bool includeExth = true,
  List<Uint8List> extraRecords = const <Uint8List>[],
}) {
  final textBytes = textHtml == null
      ? Uint8List(0)
      : Uint8List.fromList(utf8.encode(textHtml));
  final textRecordCount = textBytes.isEmpty ? 0 : 1;
  final firstImageIndex = images.isEmpty
      ? 0xFFFFFFFF
      : (firstImageIndexOverride ?? textRecordCount + 1);

  final exthRecords = <({int type, Uint8List data})>[];
  if (includeExth) {
    if (exthTitle != null) {
      exthRecords.add((type: 503, data: _utf8(exthTitle)));
    }
    for (final author in authors) {
      exthRecords.add((type: 100, data: _utf8(author)));
    }
    if (publisher != null) {
      exthRecords.add((type: 101, data: _utf8(publisher)));
    }
    if (description != null) {
      exthRecords.add((type: 103, data: _utf8(description)));
    }
    for (final subject in subjects) {
      exthRecords.add((type: 105, data: _utf8(subject)));
    }
    if (pageProgression != null) {
      exthRecords.add((type: 527, data: _utf8(pageProgression)));
    }
    if (writingMode != null) {
      exthRecords.add((type: 525, data: _utf8(writingMode)));
    }
    if (coverOffset != null) {
      exthRecords.add((type: 201, data: _u32Bytes(coverOffset)));
    }
    if (thumbOffset != null) {
      exthRecords.add((type: 202, data: _u32Bytes(thumbOffset)));
    }
  }

  final exthBody = BytesBuilder(copy: false);
  for (final record in exthRecords) {
    exthBody
      ..add(_u32Bytes(record.type))
      ..add(_u32Bytes(8 + record.data.length))
      ..add(record.data);
  }
  final exthBodyBytes = exthBody.toBytes();

  final exthHeaderLength = 12 + exthBodyBytes.length;
  final exthPadding = (4 - exthHeaderLength % 4) % 4;
  final exthBytes = includeExth
      ? (BytesBuilder(copy: false)
              ..add(_ascii('EXTH'))
              ..add(_u32Bytes(exthHeaderLength))
              ..add(_u32Bytes(exthRecords.length))
              ..add(exthBodyBytes)
              ..add(Uint8List(exthPadding)))
            .toBytes()
      : Uint8List(0);

  final fullNameBytes = _utf8(fullName);
  const palmDocHeaderLength = 16;
  const mobiHeaderLength = 232;
  final fullNameOffset =
      palmDocHeaderLength + mobiHeaderLength + exthBytes.length;
  final record0 = Uint8List(fullNameOffset + fullNameBytes.length);

  _writeU16(record0, 0, 1); // compression = none
  _writeU32(record0, 4, textBytes.length);
  _writeU16(record0, 8, textRecordCount);
  _writeU16(record0, 10, 4096);
  _writeU16(record0, 12, encryption);

  final mobi = ByteData.sublistView(record0, palmDocHeaderLength);
  _writeAsciiInto(record0, palmDocHeaderLength, 'MOBI');
  mobi.setUint32(4, mobiHeaderLength);
  mobi.setUint32(8, 2); // MOBI book
  mobi.setUint32(12, 65001); // UTF-8
  mobi.setUint32(16, 0xA11CE);
  mobi.setUint32(20, 6); // file version
  mobi.setUint32(64, images.isEmpty ? 0 : 1); // first non-book index
  mobi.setUint32(68, fullNameOffset);
  mobi.setUint32(72, fullNameBytes.length);
  mobi.setUint32(76, 1033);
  mobi.setUint32(92, firstImageIndex);
  for (final offset in const <int>[96, 100, 104, 108, 228]) {
    mobi.setUint32(offset, 0xFFFFFFFF);
  }
  mobi.setUint32(112, includeExth ? 0x40 : 0);
  mobi.setUint32(224, 0); // extra record data flags

  record0.setRange(
    palmDocHeaderLength + mobiHeaderLength,
    palmDocHeaderLength + mobiHeaderLength + exthBytes.length,
    exthBytes,
  );
  record0.setRange(fullNameOffset, record0.length, fullNameBytes);

  final records = <Uint8List>[
    record0,
    if (textBytes.isNotEmpty) textBytes,
    ...images,
    ...extraRecords,
  ];

  final pdbHeader = Uint8List(78);
  _writeAsciiInto(
    pdbHeader,
    0,
    fullName.length > 31 ? fullName.substring(0, 31) : fullName,
  );
  _writeAsciiInto(pdbHeader, 60, 'BOOK');
  _writeAsciiInto(pdbHeader, 64, 'MOBI');
  _writeU16(pdbHeader, 76, records.length);

  final table = Uint8List(records.length * 8);
  var offset = pdbHeader.length + table.length;
  for (var i = 0; i < records.length; i++) {
    _writeU32(table, i * 8, offset);
    offset += records[i].length;
  }

  final out = BytesBuilder(copy: false)
    ..add(pdbHeader)
    ..add(table);
  for (final record in records) {
    out.add(record);
  }
  return out.toBytes();
}

/// 构造最小合法 PNG 头部（精确指定宽高）。
Uint8List fakeMobiPng(int width, int height) {
  final bytes = Uint8List(33);
  bytes.setRange(0, 8, const <int>[
    0x89,
    0x50,
    0x4E,
    0x47,
    0x0D,
    0x0A,
    0x1A,
    0x0A,
  ]);
  final view = ByteData.sublistView(bytes);
  view.setUint32(8, 13);
  bytes.setRange(12, 16, utf8.encode('IHDR'));
  view
    ..setUint32(16, width)
    ..setUint32(20, height);
  return bytes;
}

Uint8List _utf8(String value) => Uint8List.fromList(utf8.encode(value));

Uint8List _ascii(String value) => Uint8List.fromList(value.codeUnits);

Uint8List _u32Bytes(int value) {
  final bytes = Uint8List(4);
  _writeU32(bytes, 0, value);
  return bytes;
}

void _writeAsciiInto(Uint8List target, int offset, String value) {
  final bytes = value.codeUnits;
  final count = offset + bytes.length <= target.length
      ? bytes.length
      : target.length - offset;
  for (var i = 0; i < count; i++) {
    target[offset + i] = bytes[i];
  }
}

void _writeU16(Uint8List target, int offset, int value) {
  target[offset] = (value >> 8) & 0xFF;
  target[offset + 1] = value & 0xFF;
}

void _writeU32(Uint8List target, int offset, int value) {
  target[offset] = (value >> 24) & 0xFF;
  target[offset + 1] = (value >> 16) & 0xFF;
  target[offset + 2] = (value >> 8) & 0xFF;
  target[offset + 3] = value & 0xFF;
}
