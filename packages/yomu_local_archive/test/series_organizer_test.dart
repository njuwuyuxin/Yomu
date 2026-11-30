import 'package:test/test.dart';
import 'package:yomu_local_archive/yomu_local_archive.dart';

void main() {
  group('parseComicTitleAndVolume & inferTitlesFromFileName', () {
    test('覆盖常见中日英 EPUB/CBZ 杂乱命名、全半角与中文字卷号', () {
      final cases =
          <({String input, String series, String number, double sort})>[
            (
              input: '[Kmoe] 迷宫饭 01 (台版)[高清].epub',
              series: '迷宫饭',
              number: '1',
              sort: 1,
            ),
            (input: '海贼王01.epub', series: '海贼王', number: '1', sort: 1),
            (
              input: '葬送的芙莉莲 第十二卷.epub',
              series: '葬送的芙莉莲',
              number: '12',
              sort: 12,
            ),
            (input: '迷宫饭 卷03 [完结].epub', series: '迷宫饭', number: '3', sort: 3),
            (input: '迷宫饭 04卷.epub', series: '迷宫饭', number: '4', sort: 4),
            (input: '间谍过家家 (05).epub', series: '间谍过家家', number: '5', sort: 5),
            (
              input: '葬送的芙莉莲 02 - 冒险的终点.epub',
              series: '葬送的芙莉莲',
              number: '2',
              sort: 2,
            ),
            (
              input: 'Ｆｒｉｅｒｅｎ　Ｖｏｌ．０７.epub',
              series: 'Frieren',
              number: '7',
              sort: 7,
            ),
            (
              input: 'Dr. Stone Vol.01.cbz',
              series: 'Dr. Stone',
              number: '1',
              sort: 1,
            ),
            (input: '再见绘梨 (上).epub', series: '再见绘梨', number: '1', sort: 1),
            (input: '再见绘梨 (下).epub', series: '再见绘梨', number: '3', sort: 3),
            (input: 'Handbook 1.cbz', series: 'Handbook', number: '1', sort: 1),
            (input: 'Step 02.cbz', series: 'Step', number: '2', sort: 2),
          ];

      for (final c in cases) {
        final parsed = parseComicTitleAndVolume(c.input);
        expect(parsed.seriesTitle, c.series, reason: 'input=${c.input}');
        expect(parsed.number, c.number, reason: 'input=${c.input}');
        expect(parsed.numberSort, c.sort, reason: 'input=${c.input}');
        expect(parsed.hasVolumeToken, isTrue, reason: 'input=${c.input}');
      }
    });

    test('边界值：空串、纯数字、年份与海上等词不误切', () {
      final empty = parseComicTitleAndVolume('');
      expect(empty.seriesTitle, isEmpty);
      expect(empty.hasVolumeToken, isFalse);

      final pureNum = parseComicTitleAndVolume('04.cbz');
      expect(pureNum.seriesTitle, isEmpty);
      expect(pureNum.number, '4');
      expect(pureNum.numberSort, 4);

      final year = parseComicTitleAndVolume('Classic Comic (2024).epub');
      expect(year.seriesTitle, 'Classic Comic');
      expect(year.number, isEmpty);
      expect(year.hasVolumeToken, isFalse);

      final wordWithShang = parseComicTitleAndVolume('海上钢琴师.epub');
      expect(wordWithShang.seriesTitle, '海上钢琴师');
      expect(wordWithShang.hasVolumeToken, isFalse);
    });

    test('inferTitlesFromFileName 在通用目录或单卷目录下优先使用 EPUB dc:title 推断系列', () {
      final a = inferTitlesFromFileName(
        'book_9981.epub',
        parentFolderName: 'Downloads',
        embeddedTitle: '葬送的芙莉莲 第01卷 [Kmoe]',
      );
      expect(a.seriesTitle, '葬送的芙莉莲');
      expect(a.number, '1');
      expect(a.numberSort, 1);

      final b = inferTitlesFromFileName(
        'book_9982.epub',
        parentFolderName: '未整理',
        embeddedTitle: '葬送的芙莉莲 第02卷',
      );
      expect(b.seriesTitle, '葬送的芙莉莲');
      expect(b.number, '2');

      // 每卷独立文件夹（如 `迷宫饭 第01卷/`、`迷宫饭 第02卷/`）自动收敛为同一系列
      final c1 = inferTitlesFromFileName(
        '001.epub',
        parentFolderName: '迷宫饭 第01卷',
      );
      final c2 = inferTitlesFromFileName(
        '002.epub',
        parentFolderName: '迷宫饭 第02卷',
      );
      expect(c1.seriesTitle, '迷宫饭');
      expect(c2.seriesTitle, '迷宫饭');

      // 规范专用目录（如 `孤独摇滚`、`Series_001`）仍保持目录归组不被破坏
      final dedicated = inferTitlesFromFileName(
        '04.cbz',
        parentFolderName: '孤独摇滚',
      );
      expect(dedicated.seriesTitle, '孤独摇滚');
      expect(dedicated.number, '4');

      final numberedDir = inferTitlesFromFileName(
        'Issue_01.cbz',
        parentFolderName: 'Series_001',
      );
      expect(numberedDir.seriesTitle, 'Series_001');
    });
  });

  group('planAutoOrganizeSeries 智能整理规划器', () {
    final t0 = DateTime.utc(2026, 1, 1);

    test('空列表与单个系列不产出建议', () {
      expect(
        planAutoOrganizeSeries(const <OrganizeSeriesCandidate>[]),
        isEmpty,
      );
      expect(
        planAutoOrganizeSeries(<OrganizeSeriesCandidate>[
          OrganizeSeriesCandidate(
            id: 'local:s1',
            title: '迷宫饭 第1卷',
            booksCount: 1,
            createdAt: t0,
          ),
        ]),
        isEmpty,
      );
    });

    test('同一系列零散单卷（不同卷号写法与标签）自动聚合成 1 组并推荐干净标题', () {
      final suggestions = planAutoOrganizeSeries(<OrganizeSeriesCandidate>[
        OrganizeSeriesCandidate(
          id: 'local:s1',
          title: '[Kmoe] 迷宫饭 第01卷 (台版)',
          booksCount: 1,
          createdAt: t0,
        ),
        OrganizeSeriesCandidate(
          id: 'local:s2',
          title: '迷宫饭 02 [高清]',
          booksCount: 1,
          createdAt: t0.add(const Duration(minutes: 1)),
        ),
        OrganizeSeriesCandidate(
          id: 'local:s3',
          title: '迷宫饭03',
          booksCount: 1,
          createdAt: t0.add(const Duration(minutes: 2)),
        ),
        OrganizeSeriesCandidate(
          id: 'local:other',
          title: '孤独摇滚',
          booksCount: 6,
          createdAt: t0,
        ),
      ]);

      expect(suggestions, hasLength(1));
      final g = suggestions.single;
      expect(g.suggestedTitle, '迷宫饭');
      expect(g.sourceSeriesIds.toSet(), <String>{
        'local:s1',
        'local:s2',
        'local:s3',
      });
      expect(g.totalBooksCount, 3);
      expect(g.reason, SeriesMergeReason.sameNormalizedTitle);
    });

    test('分散在不同自定义目录名下的 EPUB 通过各卷书名共同指向同一系列', () {
      final suggestions = planAutoOrganizeSeries(<OrganizeSeriesCandidate>[
        OrganizeSeriesCandidate(
          id: 'local:dirA',
          title: '朋友分享A',
          booksCount: 1,
          bookNames: const <String>['海贼王 第01卷'],
          createdAt: t0,
        ),
        OrganizeSeriesCandidate(
          id: 'local:dirB',
          title: '朋友分享B',
          booksCount: 1,
          bookNames: const <String>['海贼王 第02卷'],
          createdAt: t0.add(const Duration(minutes: 5)),
        ),
      ]);

      expect(suggestions, hasLength(1));
      expect(suggestions.single.suggestedTitle, '海贼王');
      expect(suggestions.single.reason, SeriesMergeReason.bookTitleMatch);
      expect(suggestions.single.sourceSeriesIds, hasLength(2));
    });

    test('同作者带副标题散卷可按前缀匹配，不同作者绝不误合并', () {
      final suggestions = planAutoOrganizeSeries(<OrganizeSeriesCandidate>[
        OrganizeSeriesCandidate(
          id: 'local:main',
          title: '葬送的芙莉莲',
          booksCount: 5,
          authors: const <String>['山田钟人'],
          createdAt: t0,
        ),
        OrganizeSeriesCandidate(
          id: 'local:sub',
          title: '葬送的芙莉莲：一考篇',
          booksCount: 1,
          authors: const <String>['山田钟人'],
          createdAt: t0.add(const Duration(days: 1)),
        ),
        OrganizeSeriesCandidate(
          id: 'local:diffAuthor',
          title: '葬送的芙莉莲：同人画集',
          booksCount: 1,
          authors: const <String>['路人甲'],
          createdAt: t0.add(const Duration(days: 2)),
        ),
      ]);

      expect(suggestions, hasLength(1));
      expect(suggestions.single.targetSeriesId, 'local:main');
      expect(suggestions.single.sourceSeriesIds, <String>[
        'local:main',
        'local:sub',
      ]);
      expect(suggestions.single.reason, SeriesMergeReason.authorPrefixMatch);
    });

    test('全部已锁定系列跳过；部分锁定时以已锁定系列为锚点并保留其标题', () {
      final skipped = planAutoOrganizeSeries(<OrganizeSeriesCandidate>[
        OrganizeSeriesCandidate(
          id: 'local:l1',
          title: '作品A Vol.1',
          booksCount: 1,
          metadataLocked: true,
          createdAt: t0,
        ),
        OrganizeSeriesCandidate(
          id: 'local:l2',
          title: '作品A Vol.2',
          booksCount: 1,
          metadataLocked: true,
          createdAt: t0,
        ),
      ]);
      expect(skipped, isEmpty);

      final anchored = planAutoOrganizeSeries(<OrganizeSeriesCandidate>[
        OrganizeSeriesCandidate(
          id: 'local:u1',
          title: '迷宫饭 第04卷',
          booksCount: 1,
          metadataLocked: false,
          createdAt: t0,
        ),
        OrganizeSeriesCandidate(
          id: 'local:locked',
          title: '迷宫饭（精校版）',
          booksCount: 3,
          metadataLocked: true,
          createdAt: t0.add(const Duration(days: 1)),
        ),
      ]);
      expect(anchored, hasLength(1));
      expect(anchored.single.targetSeriesId, 'local:locked');
      expect(anchored.single.suggestedTitle, '迷宫饭（精校版）');
    });

    test('过短 ASCII 键不误合并', () {
      final suggestions = planAutoOrganizeSeries(<OrganizeSeriesCandidate>[
        OrganizeSeriesCandidate(
          id: 'local:x1',
          title: 'X 01',
          booksCount: 1,
          createdAt: t0,
        ),
        OrganizeSeriesCandidate(
          id: 'local:x2',
          title: 'X 02',
          booksCount: 1,
          createdAt: t0,
        ),
      ]);
      expect(suggestions, isEmpty);
    });
  });
}
