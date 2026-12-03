import 'dart:convert';
import 'dart:typed_data';

/// 测试专用的极简 MOBI 构造器（无 EXTH）：1 个 PalmDOC 头记录 + N 个图片记录。
///
/// 只用于验证 App 侧存储种类分派、封面提取与按页读取，不覆盖元数据解析
/// （元数据解析由 `packages/yomu_local_archive` 的 MobiComicReader 单测覆盖）。
Uint8List buildMinimalMobi(
  List<Uint8List> images, {
  String fullName = 'Mobi Test',
}) {
  final fullNameBytes = Uint8List.fromList(utf8.encode(fullName));
  const record0Length = 248; // 16 字节 PalmDOC + 232 字节 MOBI 头
  final record0 = Uint8List(record0Length + fullNameBytes.length);
  final view = ByteData.sublistView(record0);

  view
    ..setUint16(0, 1) // 无压缩
    ..setUint32(4, 0) // 文本长度
    ..setUint16(8, 0) // 文本记录数
    ..setUint16(10, 4096)
    ..setUint16(12, 0); // 非 DRM

  _writeAscii(record0, 16, 'MOBI');
  view
    ..setUint32(20, 232)
    ..setUint32(24, 2)
    ..setUint32(28, 65001)
    ..setUint32(36, 6)
    ..setUint32(84, record0Length)
    ..setUint32(88, fullNameBytes.length)
    ..setUint32(108, 1) // 首个图片记录（记录 0 是头）
    ..setUint32(128, 0); // 无 EXTH

  record0.setRange(record0Length, record0.length, fullNameBytes);

  final records = <Uint8List>[record0, ...images];
  final pdbHeader = Uint8List(78);
  _writeAscii(pdbHeader, 0, 'Mobi Test');
  _writeAscii(pdbHeader, 60, 'BOOK');
  _writeAscii(pdbHeader, 64, 'MOBI');
  final headerView = ByteData.sublistView(pdbHeader);
  headerView.setUint16(76, records.length);

  final table = Uint8List(records.length * 8);
  final tableView = ByteData.sublistView(table);
  var offset = pdbHeader.length + table.length;
  for (var i = 0; i < records.length; i++) {
    tableView.setUint32(i * 8, offset);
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
Uint8List minimalMobiPng(int width, int height) {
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

void _writeAscii(Uint8List target, int offset, String value) {
  for (var i = 0; i < value.length && offset + i < target.length; i++) {
    target[offset + i] = value.codeUnitAt(i);
  }
}
