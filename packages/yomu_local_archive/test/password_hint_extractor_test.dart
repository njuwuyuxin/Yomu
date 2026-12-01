import 'package:test/test.dart';
import 'package:yomu_local_archive/yomu_local_archive.dart';

void main() {
  group('extractFilenamePasswordHints', () {
    test('extracts explicit Chinese and English password markers', () {
      expect(extractFilenamePasswordHints('37密码0913.pdf'), <String>['0913']);
      expect(extractFilenamePasswordHints('野兽41密码4541.pdf'), <String>['4541']);
      expect(extractFilenamePasswordHints('野兽34密码1708.pdf'), <String>['1708']);
      expect(extractFilenamePasswordHints('野兽36密码2034.pdf'), <String>['2034']);
      expect(extractFilenamePasswordHints('解压密码：abc_123.cbz'), <String>[
        'abc_123',
      ]);
      expect(extractFilenamePasswordHints('Comic_pwd_9527.zip'), <String>[
        '9527',
      ]);
      expect(
        extractFilenamePasswordHints('Series password=secret!.pdf'),
        <String>['secret!'],
      );
    });

    test('extracts trailing colon password hints (full-width & ASCII)', () {
      expect(extractFilenamePasswordHints('野兽48：5455.pdf'), <String>['5455']);
      expect(extractFilenamePasswordHints('野兽49：2356.pdf'), <String>['2356']);
      expect(extractFilenamePasswordHints('特刊 01：6491.pdf'), <String>['6491']);
      expect(extractFilenamePasswordHints('Chapter 10: aB34.pdf'), <String>[
        'aB34',
      ]);
    });

    test(
      'extracts parenthesized and bracketed tokens while skipping ranges',
      () {
        expect(extractFilenamePasswordHints('野兽52（6491）.pdf'), <String>[
          '6491',
        ]);
        expect(extractFilenamePasswordHints('野兽53（6491）.pdf'), <String>[
          '6491',
        ]);
        expect(extractFilenamePasswordHints('Manga [pass99].cbz'), <String>[
          'pass99',
        ]);
        expect(extractFilenamePasswordHints('第一季（1-36）完结.pdf'), isEmpty);
        expect(extractFilenamePasswordHints('Manga (Vol.01).cbz'), isEmpty);
      },
    );

    test('returns empty list for blank or plain titles without hints', () {
      expect(extractFilenamePasswordHints(''), isEmpty);
      expect(extractFilenamePasswordHints('野兽54.pdf'), isEmpty);
      expect(extractFilenamePasswordHints('特刊 02.pdf'), isEmpty);
      expect(extractFilenamePasswordHints('01-09.pdf'), isEmpty);
    });
  });
}
