import 'dart:convert';
import 'dart:typed_data';

import 'package:test/test.dart';
import 'package:yomu_domain/yomu_domain.dart';
import 'package:yomu_local_archive/yomu_local_archive.dart';

import 'support/mobi_builder.dart';

void main() {
  group('MobiComicReader', () {
    test('解析漫画 MOBI：页序、封面索引、缩略图排除、EXTH 元数据与阅读方向', () async {
      final cover = fakeMobiPng(600, 900);
      final thumbnail = fakeMobiPng(80, 120);
      final page1 = fakeMobiPng(800, 1200);
      final page2 = fakeMobiPng(1000, 1400);
      final mobi = buildTestMobi(
        fullName: '葬送的芙莉莲 第01卷',
        exthTitle: '葬送的芙莉莲 Vol.01',
        authors: const <String>['山田钟人', '阿部司'],
        publisher: '小学馆',
        description: '勇者一行讨伐魔王之后的故事。',
        subjects: const <String>['奇幻', '治愈'],
        pageProgression: 'rtl',
        images: <Uint8List>[cover, thumbnail, page1, page2],
        coverOffset: 0,
        thumbOffset: 1,
        extraRecords: <Uint8List>[
          Uint8List.fromList(utf8.encode('FLIS')),
          Uint8List.fromList(utf8.encode('FCIS')),
        ],
      );

      expect(sniffContainerMagic(mobi), ContainerMagic.mobi);
      final reader = await openComicArchive(MemoryByteSource(mobi));
      expect(reader, isA<MobiComicReader>());
      expect(reader.pages, hasLength(3));

      expect(reader.pages[0].width, 600);
      expect(reader.pages[0].height, 900);
      expect(reader.pages[1].width, 800);
      expect(reader.pages[2].width, 1000);
      expect(reader.pages[0].mediaType, 'image/png');
      expect(reader.pages[0].entryName, 'image_00001.png');

      final meta = reader.embeddedMetadata!;
      expect(meta.title, '葬送的芙莉莲 Vol.01');
      expect(meta.authors, const <String>['山田钟人', '阿部司']);
      expect(meta.publisher, '小学馆');
      expect(meta.summary, '勇者一行讨伐魔王之后的故事。');
      expect(meta.tags, const <String>['奇幻', '治愈']);
      expect(meta.readingDirection, ReadingDirection.rightToLeft);
      expect(meta.frontCoverPageIndex, 0);

      expect(reader.chapters, isEmpty);
      expect(await reader.readPage(1), cover);
      expect(await reader.readPage(2), page1);
      expect(await reader.readPage(3), page2);
      expect(await reader.readCoverImage(), isNull);
      await reader.close();
    });

    test('首图索引缺失时回退为扫描文本记录之后的记录，且不误报封面', () async {
      final page1 = fakeMobiPng(720, 1080);
      final page2 = fakeMobiPng(720, 1080);
      final mobi = buildTestMobi(
        exthTitle: 'Fallback Manga',
        images: <Uint8List>[page1, page2],
        firstImageIndexOverride: 0xFFFFFFFF,
      );

      final reader = await MobiComicReader.open(MemoryByteSource(mobi));
      expect(reader.pages, hasLength(2));
      expect(reader.embeddedMetadata.frontCoverPageIndex, isNull);
      expect(await reader.readPage(1), page1);
      expect(await reader.readPage(2), page2);
      await reader.close();
    });

    test('无 EXTH 时回退 PalmDB 全名，阅读方向未知', () async {
      final page = fakeMobiPng(800, 1200);
      final mobi = buildTestMobi(
        fullName: 'Lone Wolf Vol.2',
        exthTitle: null,
        includeExth: false,
        images: <Uint8List>[page],
      );

      final reader = await MobiComicReader.open(MemoryByteSource(mobi));
      expect(reader.embeddedMetadata.title, 'Lone Wolf Vol.2');
      expect(reader.embeddedMetadata.authors, isEmpty);
      expect(
        reader.embeddedMetadata.readingDirection,
        ReadingDirection.unknown,
      );
      await reader.close();
    });

    test('横向书写模式 horizontal-rl 视为从右向左阅读', () async {
      final page = fakeMobiPng(800, 1200);
      final mobi = buildTestMobi(
        writingMode: 'horizontal-rl',
        images: <Uint8List>[page],
      );

      final reader = await MobiComicReader.open(MemoryByteSource(mobi));
      expect(
        reader.embeddedMetadata.readingDirection,
        ReadingDirection.rightToLeft,
      );
      await reader.close();
    });

    test('纯文字 MOBI（无图片记录）抛出 noImages', () async {
      final mobi = buildTestMobi(
        textHtml: '<html><body>${'text ' * 200}</body></html>',
      );

      await expectLater(
        () => MobiComicReader.open(MemoryByteSource(mobi)),
        throwsA(
          isA<ArchiveException>().having(
            (error) => error.kind,
            'kind',
            ArchiveErrorKind.noImages,
          ),
        ),
      );
    });

    test('DRM 加密 MOBI 明确拒绝且不进入密码解锁流程', () async {
      final mobi = buildTestMobi(
        images: <Uint8List>[fakeMobiPng(800, 1200)],
        encryption: 2,
      );

      await expectLater(
        () => MobiComicReader.open(MemoryByteSource(mobi)),
        throwsA(
          isA<ArchiveException>()
              .having(
                (error) => error.kind,
                'kind',
                ArchiveErrorKind.unsupportedContainer,
              )
              .having((error) => error.detail, 'detail', contains('DRM')),
        ),
      );
    });

    test('记录表越界或截断时抛出 corruptedArchive', () async {
      final valid = buildTestMobi(images: <Uint8List>[fakeMobiPng(800, 1200)]);
      final truncated = Uint8List.sublistView(valid, 0, 78);
      await expectLater(
        () => MobiComicReader.open(MemoryByteSource(truncated)),
        throwsA(
          isA<ArchiveException>().having(
            (error) => error.kind,
            'kind',
            ArchiveErrorKind.corruptedArchive,
          ),
        ),
      );
    });

    test('非 MOBI 二进制不会被误判', () async {
      final bytes = Uint8List(120);
      await expectLater(
        () => MobiComicReader.open(MemoryByteSource(bytes)),
        throwsA(
          isA<ArchiveException>().having(
            (error) => error.kind,
            'kind',
            ArchiveErrorKind.unsupportedContainer,
          ),
        ),
      );
    });
  });

  test('isMobiComicPath 只识别 mobi / azw / prc，并过滤隐藏项', () {
    expect(isMobiComicPath('vol.mobi'), isTrue);
    expect(isMobiComicPath('dir/Vol.01.AZW'), isTrue);
    expect(isMobiComicPath('book.prc'), isTrue);
    expect(isMobiComicPath('book.cbz'), isFalse);
    expect(isMobiComicPath('__MACOSX/book.mobi'), isFalse);
    expect(isMobiComicPath('.hidden.mobi'), isFalse);
  });
}
