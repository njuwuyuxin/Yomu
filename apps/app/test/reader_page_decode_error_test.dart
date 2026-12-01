import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import 'support/fake_reader.dart';
import 'support/reader_harness.dart';

/// 页图字节读到了却解不出来（损坏 / 非图片 / 超大）时，必须给一句**准确**的提示，
/// 而不是留一个空白页或让 Flutter 抛默认错误块。
void main() {
  testWidgets('页图无法解码：显示"这一页显示不出来"与可操作提示', (WidgetTester tester) async {
    final junkDir = Directory.systemTemp.createTempSync('yomu_junk_page_');
    addTearDown(() => junkDir.deleteSync(recursive: true));
    // 不是任何图片格式的字节：Image.memory 解码必然失败。
    File('${junkDir.path}/junk.png').writeAsBytesSync(<int>[0, 1, 2, 3, 4]);

    await pumpReader(
      tester,
      repository: FakeReaderRepository(
        pageDirectory: junkDir.path,
        pageNames: const <String>['junk'],
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text("This page can't be shown"), findsOneWidget);
    expect(find.textContaining('damaged or unsupported'), findsOneWidget);
  });
}
