import 'package:flutter_test/flutter_test.dart';

import '../../../../tool/ci_checks.dart';
import '../../../../tool/ci_dart_scanner.dart';

void main() {
  group('P2-5 ci_dart_scanner', () {
    test('detects multiline class/mixin/extension/extension type headers', () {
      const source = '''
class MultilineClass
    extends BaseClass
    with MixinA, MixinB {
  int a = 1;
  int b = 2;
}

mixin MultilineMixin
    on State<Foo>,
        TickerProviderStateMixin<Foo> {
  void tick() {}
}

extension MultilineExt
    on String {
  bool get isBlank => trim().isEmpty;
}

extension type const UserId(String value)
    implements Object {
  bool get isValid => value.isNotEmpty;
}
''';
      final blocks = scanDartTypeBlocks(source);
      expect(blocks.map((b) => '${b.kind}:${b.name}'), <String>[
        'class:MultilineClass',
        'mixin:MultilineMixin',
        'extension:MultilineExt',
        'extension type:UserId',
      ]);
      expect(blocks[0].startLine, 1);
      expect(blocks[0].lineCount, 6);
      expect(blocks[0].onTypes, isEmpty);
      expect(blocks[1].startLine, 8);
      expect(blocks[1].lineCount, 5);
      expect(blocks[1].onTypes, <String>['State', 'TickerProviderStateMixin']);
      expect(blocks[2].startLine, 14);
      expect(blocks[2].lineCount, 4);
      expect(blocks[2].onTypes, <String>['String']);
      expect(blocks[3].startLine, 19);
      expect(blocks[3].lineCount, 4);
      expect(blocks[3].onTypes, isEmpty);
    });

    test('extracts onTypes with nested generics and implements clauses', () {
      const source = '''
mixin _ShelfState<T extends Object>
    on ConsumerState<LibraryScreen>,
        TickerProviderStateMixin<LibraryScreen>
    implements Diagnosticable {
  void run() {}
}

extension _MutatorExt<K, V> on Map<K, List<V>> {
  int get count => length;
}
''';
      final blocks = scanDartTypeBlocks(source);
      expect(blocks, hasLength(2));
      expect(blocks[0].onTypes, <String>[
        'ConsumerState',
        'TickerProviderStateMixin',
      ]);
      expect(blocks[1].onTypes, <String>['Map']);
    });

    test('ignores braces inside strings, raw strings, and comments', () {
      const source = '''
class BraceHeavy {
  // } fake close in line comment
  /* } /* nested } */ still comment */
  final s1 = '}}} not closing';
  final s2 = r"}}} raw string";
  final s3 = \'\'\'
    }}}
  \'\'\';
  final s4 = 'interp \${1 + 2} still string }';
  int tail = 42;
}
''';
      final blocks = scanDartTypeBlocks(source);
      expect(blocks, hasLength(1));
      expect(blocks.single.name, 'BraceHeavy');
      expect(blocks.single.lineCount, 11);
    });

    test(
      'skips semicolon mixin applications without bleeding into next class',
      () {
        const source = '''
class Combined = Base with MixinA, MixinB;

class RealClass {
  final int x = 0;
}
''';
        final blocks = scanDartTypeBlocks(source);
        expect(blocks.map((b) => b.name), <String>['RealClass']);
        expect(blocks.single.lineCount, 3);
      },
    );

    test('scans both import and export directives including multiline', () {
      const source = '''
import 'package:komga_api/komga_api.dart';
export 'package:komga_api/src/errors.dart'
    show KomgaError;
// export 'package:komga_api/commented.dart';
final s = "export 'package:komga_api/in_string.dart';";
''';
      final directives = scanDartDirectives(source);
      expect(directives, hasLength(2));
      expect(directives[0].keyword, 'import');
      expect(directives[0].uri, 'package:komga_api/komga_api.dart');
      expect(directives[0].line, 1);
      expect(directives[1].keyword, 'export');
      expect(directives[1].uri, 'package:komga_api/src/errors.dart');
      expect(directives[1].line, 2);
    });

    test(
      'scans enum blocks, conditional import/export URIs, and part directives',
      () {
        const source = '''
import 'stub.dart'
    if (dart.library.io) 'package:drift/native.dart'
    if (dart.library.js_interop) 'web.dart';
export 'base.dart' if (dart.library.io) 'package:komga_api/komga_api.dart';
part 'sub_part.dart';
part of 'parent.dart';

enum EnhancedMode {
  a,
  b;

  bool get isA => this == a;
}
''';
        final directives = scanDartDirectives(source);
        expect(
          directives.map((d) => '${d.keyword}:${d.uri}@${d.line}'),
          <String>[
            'import:stub.dart@1',
            'import:package:drift/native.dart@2',
            'import:web.dart@3',
            'export:base.dart@4',
            'export:package:komga_api/komga_api.dart@4',
            'part:sub_part.dart@5',
          ],
        );

        final blocks = scanDartTypeBlocks(source);
        expect(blocks, hasLength(1));
        expect(blocks.single.kind, 'enum');
        expect(blocks.single.name, 'EnhancedMode');
        expect(blocks.single.startLine, 8);
        expect(blocks.single.lineCount, 6);
      },
    );

    test('scanUiRawExceptionSource blocks on Object and PlatformException in UI while allowing ShelfFailure and extensions', () {
      const source = '''
extension _ObjHelper on Object {
  String get label => toString();
}

void demo() {
  try {
    doWork();
  } on ShelfFailure catch (f) {
    handle(f);
  } on Object catch (e) {
    log(e);
  } on PlatformException catch (e) {
    log(e);
  } on FileSystemException {
    log('fs');
  }
}
''';
      final violations = scanUiRawExceptionSource(
        source,
        'apps/app/lib/src/screens/demo_screen.dart',
      );
      expect(violations, hasLength(3));
      expect(violations[0], contains('on Object'));
      expect(violations[1], contains('on PlatformException'));
      expect(violations[2], contains('on FileSystemException'));
    });

    test('scanUiSourceTypeLeakSource blocks kLocalSourceKey comparisons and isLocal in UI', () {
      const source = '''
void build(BuildContext context) {
  if (query.sourceKey == kLocalSourceKey) {
    refresh();
  }
  if (isLocalSourceKey(scope)) {
    doLocal();
  }
  if (book.isLocal) {
    mark();
  }
  // isLocalSourceKey in comment is ignored
  const literal = 'book.isLocal';
}
''';
      final violations = scanUiSourceTypeLeakSource(
        source,
        'apps/app/lib/src/widgets/demo_widget.dart',
      );
      expect(violations, hasLength(3));
      expect(violations[0], contains('== kLocalSourceKey'));
      expect(violations[1], contains('isLocalSourceKey('));
      expect(violations[2], contains('.isLocal'));
    });
  });
}
