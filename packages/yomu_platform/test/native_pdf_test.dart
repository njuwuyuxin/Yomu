import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:yomu_platform/yomu_platform.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('LMB-11 ChannelNativePdfBridge', () {
    test(
      'inspect 解析页尺寸与大纲，renderPage 支持标准与高清宽度参数，加密 PDF 抛出 invalidPassword',
      () async {
        const channel = MethodChannel('yomu/native_pdf_test');
        final capturedWidths = <int>[];
        final capturedClips = <({double? top, double? bottom})>[];

        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(channel, (MethodCall call) async {
              final args = call.arguments as Map<Object?, Object?>;
              switch (call.method) {
                case 'inspect':
                  if (args['filePath'] == '/legacy_locked.pdf') {
                    throw PlatformException(
                      code: 'PDF_PASSWORD_UNSUPPORTED',
                      message: 'Requires Android 15+',
                    );
                  }
                  if (args['filePath'] == '/locked.pdf' &&
                      args['password'] != 'secret') {
                    throw PlatformException(
                      code: 'INVALID_PASSWORD',
                      message: 'Password required',
                    );
                  }
                  return <String, Object?>{
                    'pageCount': 2,
                    'title': 'Artbook Vol.1',
                    'author': 'Artist',
                    'pages': <Map<String, Object?>>[
                      <String, Object?>{
                        'pageNumber': 1,
                        'width': 600,
                        'height': 900,
                      },
                      <String, Object?>{
                        'pageNumber': 2,
                        'width': 720,
                        'height': 15000,
                        'gutterBands': <int>[1200, 1280, 2400, 2500],
                      },
                    ],
                    'outline': <Map<String, Object?>>[
                      <String, Object?>{'title': 'Cover', 'startPage': 1},
                      <String, Object?>{'title': 'Spread', 'startPage': 2},
                    ],
                  };
                case 'renderPage':
                  capturedWidths.add(args['targetWidthPx']! as int);
                  capturedClips.add((
                    top: args['clipTopFraction'] as double?,
                    bottom: args['clipBottomFraction'] as double?,
                  ));
                  return Uint8List.fromList(<int>[0x89, 0x50, 0x4E, 0x47]);
                case 'closeDocument':
                  return null;
                default:
                  return null;
              }
            });
        addTearDown(() {
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
              .setMockMethodCallHandler(channel, null);
        });

        final bridge = ChannelNativePdfBridge(channel: channel);
        final info = await bridge.inspect('/comic.pdf');
        expect(info.pageCount, 2);
        expect(info.title, 'Artbook Vol.1');
        expect(info.pages[1].widthPt, 720);
        expect(info.pages[1].gutterBands, <({int startPt, int endPt})>[
          (startPt: 1200, endPt: 1280),
          (startPt: 2400, endPt: 2500),
        ]);
        expect(info.outline, hasLength(2));
        expect(info.outline[1].title, 'Spread');

        // 标准渲染、高清重绘与垂直区域裁剪渲染
        await bridge.renderPage(
          filePath: '/comic.pdf',
          pageNumber: 1,
          targetWidthPx: 1600,
        );
        await bridge.renderPage(
          filePath: '/comic.pdf',
          pageNumber: 1,
          targetWidthPx: 5000,
        );
        await bridge.renderPage(
          filePath: '/comic.pdf',
          pageNumber: 2,
          targetWidthPx: 1600,
          clipTopFraction: 0.1,
          clipBottomFraction: 0.25,
        );
        expect(capturedWidths, <int>[1600, 3200, 1600]);
        expect(capturedClips[0], (top: null, bottom: null));
        expect(capturedClips[2], (top: 0.1, bottom: 0.25));

        // 加密 PDF 无密码抛出 invalidPassword，带正确密码放行
        await expectLater(
          () => bridge.inspect('/locked.pdf'),
          throwsA(
            isA<PdfPlatformException>().having(
              (e) => e.kind,
              'kind',
              PdfOpenErrorKind.invalidPassword,
            ),
          ),
        );
        final unlocked = await bridge.inspect(
          '/locked.pdf',
          password: 'secret',
        );
        expect(unlocked.pageCount, 2);

        // Android 14 及以下加密 PDF 明确抛出 passwordUnsupported
        await expectLater(
          () => bridge.inspect('/legacy_locked.pdf'),
          throwsA(
            isA<PdfPlatformException>().having(
              (e) => e.kind,
              'kind',
              PdfOpenErrorKind.passwordUnsupported,
            ),
          ),
        );

        await bridge.closeDocument('/comic.pdf');
      },
    );
  });
}
