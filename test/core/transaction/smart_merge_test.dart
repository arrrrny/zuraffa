@Tags(['slow', 'regression'])
library;

import 'dart:io';
import 'package:dart_style/dart_style.dart';
import 'package:test/test.dart';
import 'package:zuraffa/src/core/transaction/smart_merge_writer.dart';
import 'package:zuraffa_core/src/core/context/file_system.dart';
import 'package:zorphy/zorphy.dart';

void main() {
  group('SmartMergeWriter', () {
    late Directory tempDir;
    late FileSystem fs;

    setUp(() async {
      tempDir = await Directory.systemTemp.createTemp('smart_merge_test_');
      fs = FileSystem.create(root: tempDir.path);
    });

    tearDown(() async {
      if (await tempDir.exists()) {
        await tempDir.delete(recursive: true);
      }
    });

    test('creates file when no existing content', () async {
      const newContent = 'class Foo { final int x; }';
      await SmartMergeWriter.writeMerged(
        fileSystem: fs,
        path: 'test.dart',
        newContent: newContent,
      );
      final result = await fs.read('test.dart');
      expect(result, contains('class Foo'));
    });

    test('merges when file exists with GENERATED markers', () async {
      final existing = '''// GENERATED - DO NOT EDIT
class \$Todo {
  final String title;
}
// END GENERATED

class TodoHelper { static String hi() => "hi"; }
''';
      await fs.write('test.dart', existing);

      final generated = '''// GENERATED - DO NOT EDIT
class \$Todo {
  final String title;
  final bool done;
}
// END GENERATED
''';

      await SmartMergeWriter.writeMerged(
        fileSystem: fs,
        path: 'test.dart',
        newContent: generated,
      );

      final result = await fs.read('test.dart');
      expect(result, contains('done'));
      expect(result, contains('TodoHelper'));
    });

    test(
      'leaves original bytes unchanged when a generated block cannot be formatted',
      () async {
        const existing =
            '// GENERATED - DO NOT EDIT\r\n'
            'class A { final int value = 1; }\r\n'
            '// END GENERATED\r\n'
            '\r\n'
            'const custom = "kept";\r\n';
        const generated =
            '// GENERATED - DO NOT EDIT\n'
            'class A { final int value = ; }\n'
            '// END GENERATED\n';
        final file = File('${tempDir.path}/test.dart');
        await file.writeAsString(existing);
        final originalBytes = await file.readAsBytes();

        await expectLater(
          SmartMergeWriter.writeMerged(
            fileSystem: fs,
            path: 'test.dart',
            newContent: generated,
          ),
          throwsA(isA<FormatterException>()),
        );
        expect(await file.readAsBytes(), orderedEquals(originalBytes));
      },
    );

    test('rethrows permission denied errors without overwriting', () async {
      // Regression test for Finding 2: permission errors should propagate
      final testFile = File('${tempDir.path}/readonly.dart');
      const originalContent = 'class Original {}';
      await testFile.writeAsString(originalContent);

      // Make file read-only (Platform-dependent, but works on Linux/Mac)
      if (!Platform.isWindows) {
        await Process.run('chmod', ['444', testFile.path]);

        await expectLater(
          () async => await SmartMergeWriter.writeMerged(
            fileSystem: fs,
            path: 'readonly.dart',
            newContent: 'class Modified {}',
          ),
          throwsA(isA<FileSystemException>()),
          reason: 'Permission errors should propagate, not be swallowed',
        );

        // Verify original file was not overwritten
        final content = await testFile.readAsString();
        expect(content, equals(originalContent));

        // Restore permissions for cleanup
        await Process.run('chmod', ['644', testFile.path]);
      }
    });

    test('fails closed on a merge conflict without overwriting', () async {
      // A shared-line declaration makes the structural merge report a
      // conflict; the writer must NOT write the half-merged content.
      const existing = 'class A {} class User {}\n';
      const generated = 'class A {\n  int x = 0;\n}\n';
      await fs.write('conflict.dart', existing);

      await expectLater(
        () async => await SmartMergeWriter.writeMerged(
          fileSystem: fs,
          path: 'conflict.dart',
          newContent: generated,
        ),
        throwsA(isA<SmartMergeConflictException>()),
        reason: 'A conflicted merge must fail closed, not overwrite',
      );

      // The original file is untouched.
      final content = await fs.read('conflict.dart');
      expect(content, equals(existing));
    });
  });

  group('smart_merge review findings', () {
    test('extractPreservedBlocks emits only the outermost block', () {
      const block =
          '// @preserve\n'
          'class A {\n'
          '  // @preserve\n'
          '  void inner() {}\n'
          '  // @end-preserve\n'
          '}\n'
          '// @end-preserve\n';
      final blocks = RegionParser.extractPreservedBlocks(block);
      expect(blocks, hasLength(1));
    });

    test('ast diff detects a top-level const change', () {
      const existing = 'class A {}\nconst schemaVersion = 1;\n';
      const generated = 'class A {}\nconst schemaVersion = 2;\n';
      final entries = AstDiff.diff(
        existingSource: existing,
        generatedSource: generated,
      );
      expect(entries, isNotEmpty);
    });

    test('merge writes a newline after a preserved region', () {
      const existing =
          '// @preserve\n'
          'int kept = 1;\n'
          '// @end-preserve\n'
          'class A {}\n';
      final result = MergeOrchestrator.merge(
        existingContent: existing,
        generatedContent: existing,
      );
      expect(result.content, isNot(contains('@end-preserveclass')));
      expect(result.content, contains('class A'));
      expect(result.content, contains('int kept = 1;'));
    });

    test('structural merge preserves user imports and top-level variables', () {
      const existing =
          "import 'dart:async';\n"
          '\n'
          'final customFlag = true;\n'
          '\n'
          'class \$Todo {\n'
          '  final String title;\n'
          '}\n';
      const generated =
          'class \$Todo {\n'
          '  final String title;\n'
          '  final bool done;\n'
          '}\n';
      final result = MergeOrchestrator.merge(
        existingContent: existing,
        generatedContent: generated,
      );
      expect(result.content, contains("import 'dart:async';"));
      expect(result.content, contains('customFlag'));
      expect(result.content, contains('done'));
    });

    test(
      'ast diff detects indentation change inside a triple-quoted string',
      () {
        // Two vs four leading spaces on a triple-quoted payload line must
        // register as a change (CodeRabbit ast_diff.dart:157).
        const existing =
            'class A {}\n'
            'const banner = """\n'
            '  hello\n'
            '""";\n';
        const generated =
            'class A {}\n'
            'const banner = """\n'
            '    hello\n'
            '""";\n';
        final entries = AstDiff.diff(
          existingSource: existing,
          generatedSource: generated,
        );
        expect(entries, isNotEmpty);
      },
    );

    test(
      'structural merge reports a conflict for a shared-line declaration',
      () {
        const existing = 'class A {} class User {}\n';
        const generated = 'class A {\n  int x = 0;\n}\n';
        final result = MergeOrchestrator.merge(
          existingContent: existing,
          generatedContent: generated,
        );
        // The neighbour `User` must survive, and a conflict is reported.
        expect(result.conflicts, isNotEmpty);
        expect(result.content, contains('class User'));
      },
    );

    test(
      'structural merge injects a generated import the existing file lacks',
      () {
        const existing =
            'class \$Todo {\n'
            '  final String title;\n'
            '}\n';
        const generated =
            "import 'support.dart';\n"
            '\n'
            'class \$Todo {\n'
            '  final Helper? helper;\n'
            '}\n';
        final result = MergeOrchestrator.merge(
          existingContent: existing,
          generatedContent: generated,
        );
        expect(result.content, contains("import 'support.dart';"));
        expect(result.content, contains('helper'));
      },
    );

    test('region parser ignores markers inside a triple-quoted string', () {
      // A marker-looking line inside a string is not a region
      // (CodeRabbit region_parser.dart:50).
      const src =
          'const doc = """\n'
          '// GENERATED - DO NOT EDIT\n'
          'class Fake {}\n'
          '// END GENERATED\n'
          '""";\n';
      final regions = RegionParser.parse(src);
      expect(regions, isEmpty);
    });

    test('malformed crossing markers are detected', () {
      // preserve opens and closes across a generated boundary without
      // proper nesting (CodeRabbit region_parser.dart:65).
      const src =
          '// GENERATED - DO NOT EDIT\n'
          '// @preserve\n'
          '// END GENERATED\n'
          '// @end-preserve\n';
      expect(RegionParser.hasMalformedMarkers(src), isTrue);
      final result = MergeOrchestrator.merge(
        existingContent: src,
        generatedContent: '// GENERATED - DO NOT EDIT\nclass A {}\n',
      );
      expect(result.conflicts, isNotEmpty);
      expect(result.hasChanges, isFalse);
    });

    test('merge strategy does not duplicate a sole generated block', () {
      // Two existing generated regions for A and B, but the generator
      // returns only A: B keeps its region and a conflict is reported
      // (CodeRabbit merge_strategy.dart:169).
      const existing =
          '// GENERATED - DO NOT EDIT\n'
          'class A {}\n'
          '// END GENERATED\n'
          '// GENERATED - DO NOT EDIT\n'
          'class B {}\n'
          '// END GENERATED\n';
      const generated =
          '// GENERATED - DO NOT EDIT\n'
          'class A {\n  int x = 0;\n}\n'
          '// END GENERATED\n';
      final result = MergeOrchestrator.merge(
        existingContent: existing,
        generatedContent: generated,
      );
      // A is updated, B survives, no duplicate A.
      final aCount = 'class A'.allMatches(result.content).length;
      expect(aCount, 1);
      expect(result.content, contains('class B'));
    });
  });
}
