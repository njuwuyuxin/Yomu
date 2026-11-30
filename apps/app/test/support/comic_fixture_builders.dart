import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

/// 生成带有合法 PNG 签名与 IHDR 宽高信息的轻量测试图字节。
Uint8List buildFakePng(int width, int height, {int seed = 0}) {
  final b = ByteData(32)
    ..setUint32(16, width)
    ..setUint32(20, height)
    ..setUint32(24, seed);
  final bytes = b.buffer.asUint8List();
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
  bytes.setRange(12, 16, const <int>[0x49, 0x48, 0x44, 0x52]);
  return bytes;
}

/// 生成最小合法单页 PDF 字节流。
Uint8List buildMinimalPdfBytes({String label = 'Page1'}) {
  final content =
      '%PDF-1.4\n'
      '1 0 obj << /Type /Catalog /Pages 2 0 R >> endobj\n'
      '2 0 obj << /Type /Pages /Kids [3 0 R] /Count 1 >> endobj\n'
      '3 0 obj << /Type /Page /Parent 2 0 R /MediaBox [0 0 600 900] >> endobj\n'
      '% $label\n'
      'xref\n0 4\n0000000000 65535 f \n'
      'trailer << /Size 4 /Root 1 0 R >>\nstartxref\n0\n%%EOF\n';
  return Uint8List.fromList(utf8.encode(content));
}

/// 生成带标准 UTF-8 文件名与 Store / Deflate 压缩的 ZIP（可用于 CBZ / ZIP / EPUB）。
Uint8List buildZipArchive(
  Map<String, List<int>> entries, {
  bool deflate = false,
}) {
  final out = BytesBuilder();
  final cd = BytesBuilder();
  final rawDeflate = ZLibCodec(raw: true);

  for (final e in entries.entries) {
    final offset = out.length;
    final nameBytes = utf8.encode(e.key);
    final raw = Uint8List.fromList(e.value);
    final useDeflate = deflate && e.key != 'mimetype' && raw.isNotEmpty;
    final payload = useDeflate
        ? Uint8List.fromList(rawDeflate.encode(raw))
        : raw;
    final method = useDeflate ? 8 : 0;
    final crc = _crc32(raw);

    final lfh = ByteData(30)
      ..setUint32(0, 0x04034b50, Endian.little)
      ..setUint16(4, 20, Endian.little)
      ..setUint16(6, 0x0800, Endian.little)
      ..setUint16(8, method, Endian.little)
      ..setUint32(14, crc, Endian.little)
      ..setUint32(18, payload.length, Endian.little)
      ..setUint32(22, raw.length, Endian.little)
      ..setUint16(26, nameBytes.length, Endian.little);
    out
      ..add(lfh.buffer.asUint8List())
      ..add(nameBytes)
      ..add(payload);

    final cdfh = ByteData(46)
      ..setUint32(0, 0x02014b50, Endian.little)
      ..setUint16(4, 20, Endian.little)
      ..setUint16(6, 20, Endian.little)
      ..setUint16(8, 0x0800, Endian.little)
      ..setUint16(10, method, Endian.little)
      ..setUint32(16, crc, Endian.little)
      ..setUint32(20, payload.length, Endian.little)
      ..setUint32(24, raw.length, Endian.little)
      ..setUint16(28, nameBytes.length, Endian.little)
      ..setUint32(42, offset, Endian.little);
    cd
      ..add(cdfh.buffer.asUint8List())
      ..add(nameBytes);
  }

  final cdOffset = out.length;
  final cdBytes = cd.takeBytes();
  out.add(cdBytes);
  final eocd = ByteData(22)
    ..setUint32(0, 0x06054b50, Endian.little)
    ..setUint16(8, entries.length, Endian.little)
    ..setUint16(10, entries.length, Endian.little)
    ..setUint32(12, cdBytes.length, Endian.little)
    ..setUint32(16, cdOffset, Endian.little);
  out.add(eocd.buffer.asUint8List());
  return out.takeBytes();
}

/// 生成标准 POSIX USTAR 格式的 TAR/CBT 漫画包。
Uint8List buildTarArchive(Map<String, List<int>> entries) {
  final out = BytesBuilder();
  for (final e in entries.entries) {
    final data = Uint8List.fromList(e.value);
    final header = Uint8List(512);
    final nameBytes = utf8.encode(e.key);
    header.setRange(
      0,
      nameBytes.length > 100 ? 100 : nameBytes.length,
      nameBytes,
    );
    _writeAscii(header, 100, '0000644\x00');
    _writeAscii(header, 108, '0000000\x00');
    _writeAscii(header, 116, '0000000\x00');
    _writeAscii(
      header,
      124,
      '${data.length.toRadixString(8).padLeft(11, '0')}\x00',
    );
    _writeAscii(header, 136, '00000000000\x00');
    // Checksum placeholder = 8 spaces
    for (var i = 148; i < 156; i++) {
      header[i] = 0x20;
    }
    header[156] = 0x30; // '0' regular file
    _writeAscii(header, 257, 'ustar\x00');
    _writeAscii(header, 263, '00');

    var sum = 0;
    for (final b in header) {
      sum += b;
    }
    _writeAscii(header, 148, '${sum.toRadixString(8).padLeft(6, '0')}\x00 ');

    out
      ..add(header)
      ..add(data);
    final rem = data.length % 512;
    if (rem != 0) {
      out.add(Uint8List(512 - rem));
    }
  }
  // End-of-archive: two 512-byte zero blocks
  out.add(Uint8List(1024));
  return out.takeBytes();
}

/// 生成标准 `ComicInfo.xml` 字节。
List<int> buildComicInfoXml({
  required String series,
  required String title,
  String number = '1',
  String writer = 'Tester',
  String manga = 'YesAndRightToLeft',
}) {
  final xml =
      '''<?xml version="1.0" encoding="utf-8"?>
<ComicInfo>
  <Series>$series</Series>
  <Title>$title</Title>
  <Number>$number</Number>
  <Writer>$writer</Writer>
  <Manga>$manga</Manga>
</ComicInfo>''';
  return utf8.encode(xml);
}

/// 生成 EPUB3 固定版式漫画（含 `OEBPS/content.opf`、`nav.xhtml`、独立封面、RTL、可选版权文字页）。
Uint8List buildEpub3Comic({
  required String title,
  String? series,
  String? number,
  int pageCount = 4,
  bool rtl = true,
  bool deflate = true,
  bool withNavToc = true,
  bool withStandaloneCover = true,
  bool withCopyrightTextPage = false,
}) {
  final entries = <String, List<int>>{
    'mimetype': utf8.encode('application/epub+zip'),
    'META-INF/container.xml': utf8.encode('''<?xml version="1.0"?>
<container version="1.0" xmlns="urn:oasis:names:tc:opendocument:xmlns:container">
  <rootfiles>
    <rootfile full-path="OEBPS/content.opf" media-type="application/oebps-package+xml"/>
  </rootfiles>
</container>'''),
  };

  final manifestBuf = StringBuffer();
  final spineBuf = StringBuffer();
  if (withNavToc) {
    manifestBuf.writeln(
      '<item id="nav" href="nav.xhtml" media-type="application/xhtml+xml" properties="nav"/>',
    );
  }
  if (withStandaloneCover) {
    manifestBuf.writeln(
      '<item id="cover-img" href="Images/cover.png" media-type="image/png" properties="cover-image"/>',
    );
    entries['OEBPS/Images/cover.png'] = buildFakePng(600, 900, seed: 99);
  }

  for (var i = 1; i <= pageCount; i++) {
    final pad = i.toString().padLeft(3, '0');
    manifestBuf
      ..writeln(
        '<item id="p$pad" href="Text/p$pad.xhtml" media-type="application/xhtml+xml"/>',
      )
      ..writeln(
        '<item id="img$pad" href="Images/$pad.png" media-type="image/png"/>',
      );
    spineBuf.writeln('<itemref idref="p$pad"/>');
    entries['OEBPS/Text/p$pad.xhtml'] = utf8.encode(
      '<?xml version="1.0" encoding="utf-8"?>'
      '<html xmlns="http://www.w3.org/1999/xhtml"><body>'
      '<img src="../Images/$pad.png"/></body></html>',
    );
    entries['OEBPS/Images/$pad.png'] = buildFakePng(800, 1200, seed: i);
  }

  if (withCopyrightTextPage) {
    manifestBuf.writeln(
      '<item id="colophon" href="Text/colophon.xhtml" media-type="application/xhtml+xml"/>',
    );
    spineBuf.writeln('<itemref idref="colophon"/>');
    entries['OEBPS/Text/colophon.xhtml'] = utf8.encode(
      '<html><body><p>${'版权所有禁止转载' * 80}</p></body></html>',
    );
  }

  final extraMeta = StringBuffer();
  if (series != null) {
    extraMeta.writeln('<meta property="belongs-to-collection">$series</meta>');
  }
  if (number != null) {
    extraMeta.writeln('<meta property="group-position">$number</meta>');
  }

  entries['OEBPS/content.opf'] = utf8.encode(
    '''<?xml version="1.0" encoding="utf-8"?>
<package xmlns="http://www.idpf.org/2007/opf" version="3.0">
  <metadata xmlns:dc="http://purl.org/dc/elements/1.1/">
    <dc:title>$title</dc:title>
    <dc:creator>Manga Author</dc:creator>
    $extraMeta
  </metadata>
  <manifest>
    $manifestBuf
  </manifest>
  <spine page-progression-direction="${rtl ? 'rtl' : 'ltr'}">
    $spineBuf
  </spine>
</package>''',
  );

  if (withNavToc && pageCount >= 2) {
    entries['OEBPS/nav.xhtml'] = utf8.encode(
      '''<?xml version="1.0" encoding="utf-8"?>
<html xmlns="http://www.w3.org/1999/xhtml" xmlns:epub="http://www.idpf.org/2007/ops">
<body>
  <nav epub:type="toc">
    <ol>
      <li><a href="Text/p001.xhtml">第1话 启程</a></li>
      <li><a href="Text/p002.xhtml">第2话 冒险</a></li>
    </ol>
  </nav>
</body>
</html>''',
    );
  }

  return buildZipArchive(entries, deflate: deflate);
}

/// 生成 EPUB2 + SVG `<image xlink:href>` + URL 编码中文文件名 + `toc.ncx` 漫画。
Uint8List buildEpub2SvgComic({
  required String title,
  int pageCount = 3,
  bool deflate = true,
}) {
  final entries = <String, List<int>>{
    'mimetype': utf8.encode('application/epub+zip'),
    'META-INF/container.xml': utf8.encode('''<?xml version="1.0"?>
<container version="1.0" xmlns="urn:oasis:names:tc:opendocument:xmlns:container">
  <rootfiles>
    <rootfile full-path="OPS/package.opf" media-type="application/oebps-package+xml"/>
  </rootfiles>
</container>'''),
  };

  final manifestBuf = StringBuffer()
    ..writeln(
      '<item id="ncx" href="toc.ncx" media-type="application/x-dtbncx+xml"/>',
    );
  final spineBuf = StringBuffer();

  for (var i = 1; i <= pageCount; i++) {
    final cnName = '第$i页 扫描.png';
    final encodedHref = Uri.encodeComponent(cnName);
    manifestBuf
      ..writeln(
        '<item id="x$i" href="pages/page_$i.xhtml" media-type="application/xhtml+xml"/>',
      )
      ..writeln(
        '<item id="img$i" href="imgs/$encodedHref" media-type="image/png"/>',
      );
    spineBuf.writeln('<itemref idref="x$i"/>');
    entries['OPS/pages/page_$i.xhtml'] = utf8.encode(
      '<?xml version="1.0" encoding="utf-8"?>'
      '<html xmlns="http://www.w3.org/1999/xhtml"><body>'
      '<svg xmlns="http://www.w3.org/2000/svg" xmlns:xlink="http://www.w3.org/1999/xlink">'
      '<image xlink:href="../imgs/$encodedHref" width="800" height="1200"/>'
      '</svg></body></html>',
    );
    entries['OPS/imgs/$cnName'] = buildFakePng(800, 1200, seed: 200 + i);
  }

  entries['OPS/package.opf'] = utf8.encode(
    '''<?xml version="1.0" encoding="utf-8"?>
<package xmlns="http://www.idpf.org/2007/opf" version="2.0">
  <metadata xmlns:dc="http://purl.org/dc/elements/1.1/">
    <dc:title>$title</dc:title>
    <meta name="cover" content="img1"/>
  </metadata>
  <manifest>
    $manifestBuf
  </manifest>
  <spine toc="ncx">
    $spineBuf
  </spine>
</package>''',
  );

  entries['OPS/toc.ncx'] = utf8.encode('''<?xml version="1.0" encoding="utf-8"?>
<ncx xmlns="http://www.daisy.org/z3986/2005/ncx/">
  <navMap>
    <navPoint id="n1" playOrder="1">
      <navLabel><text>卷首彩页</text></navLabel>
      <content src="pages/page_1.xhtml"/>
    </navPoint>
  </navMap>
</ncx>''');

  return buildZipArchive(entries, deflate: deflate);
}

/// 生成扁平根目录 OPF + spine 直接指向图片（无 XHTML 包装）的漫画 EPUB。
Uint8List buildFlatDirectImageEpub({required String title, int pageCount = 3}) {
  final entries = <String, List<int>>{
    'mimetype': utf8.encode('application/epub+zip'),
  };
  final manifestBuf = StringBuffer();
  final spineBuf = StringBuffer();
  for (var i = 1; i <= pageCount; i++) {
    manifestBuf.writeln(
      '<item id="p$i" href="00$i.png" media-type="image/png"/>',
    );
    spineBuf.writeln('<itemref idref="p$i"/>');
    entries['00$i.png'] = buildFakePng(700, 1000, seed: 300 + i);
  }
  entries['book.opf'] = utf8.encode('''<?xml version="1.0" encoding="utf-8"?>
<package version="3.0">
  <metadata xmlns:dc="http://purl.org/dc/elements/1.1/">
    <dc:title>$title</dc:title>
  </metadata>
  <manifest>$manifestBuf</manifest>
  <spine>$spineBuf</spine>
</package>''');
  return buildZipArchive(entries, deflate: true);
}

/// 生成纯文字小说 EPUB（用于验证 `textOnlyEpub` 拦截）。
Uint8List buildTextOnlyNovelEpub({String title = 'Light Novel Vol.1'}) {
  final longText = '这是一段很长的纯文字轻小说正文内容，不包含任何漫画分镜图片。' * 40;
  return buildZipArchive(<String, List<int>>{
    'mimetype': utf8.encode('application/epub+zip'),
    'META-INF/container.xml': utf8.encode(
      '<container><rootfiles><rootfile full-path="content.opf"/></rootfiles></container>',
    ),
    'content.opf': utf8.encode('''<package>
  <metadata xmlns:dc="http://purl.org/dc/elements/1.1/"><dc:title>$title</dc:title></metadata>
  <manifest><item id="c1" href="ch1.xhtml" media-type="application/xhtml+xml"/></manifest>
  <spine><itemref idref="c1"/></spine>
</package>'''),
    'ch1.xhtml': utf8.encode('<html><body><p>$longText</p></body></html>'),
  }, deflate: true);
}

void _writeAscii(Uint8List target, int offset, String value) {
  final bytes = ascii.encode(value);
  target.setRange(offset, offset + bytes.length, bytes);
}

int _crc32(Uint8List data) {
  var crc = 0xFFFFFFFF;
  for (final byte in data) {
    crc ^= byte;
    for (var i = 0; i < 8; i++) {
      final mask = -(crc & 1);
      crc = (crc >>> 1) ^ (0xEDB88320 & mask);
    }
  }
  return (~crc) & 0xFFFFFFFF;
}
