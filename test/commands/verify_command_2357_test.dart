// Issue #2357 — `zfa verify` must run the project's REAL suite and pick the
// right driver: `flutter` for a Flutter package (a Flutter suite only runs
// under `flutter test`; `dart test` cannot resolve `flutter_test` from the
// SDK), `dart` otherwise. A package with no `test/` directory declares no
// suite: verify SKIPS with a stated reason instead of failing on
// "Could not find package `test`", and exits 0 — or 3 under `--strict`.
//
// The command is exercised through its injectable seams (process runner +
// log sink) so the contract is pinned without spawning a real
// `flutter`/`dart` child.
library;

import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:test/test.dart';
import 'package:zuraffa/src/commands/verify_command.dart';

void main() {
  late Directory project;
  late List<String> calls;
  late List<String> lines;
  late VerifyCommand command;

  /// A fake process runner: records each `driver args` invocation and
  /// answers with the configured exit code per step.
  Future<int> Function(String, List<String>, String) runnerFor(
    Map<String, int> codes,
  ) {
    return (executable, args, _) async {
      calls.add('$executable ${args.join(' ')}');
      final key = args.isEmpty ? '' : args.first;
      return codes[key] ?? 0;
    };
  }

  void writePubspec(String body) {
    File(p.join(project.path, 'pubspec.yaml')).writeAsStringSync(body);
  }

  setUp(() {
    project = Directory.systemTemp.createTempSync('zfa_verify_2357_');
    calls = <String>[];
    lines = <String>[];
  });

  tearDown(() {
    if (project.existsSync()) project.deleteSync(recursive: true);
  });

  group('Flutter package runs flutter test', () {
    test('uses the flutter driver for pub get / analyze / test', () async {
      writePubspec('''
name: flutter_app
environment:
  sdk: ^3.11.0
dependencies:
  flutter:
    sdk: flutter
''');
      Directory(p.join(project.path, 'test')).createSync();
      command = VerifyCommand(
        process: runnerFor(<String, int>{}),
        log: lines.add,
      );

      final code = await command.verifyProject(project.path, strict: false);

      expect(code, 0);
      expect(calls, <String>[
        'flutter pub get',
        'flutter analyze',
        'flutter test',
      ]);
      expect(lines, contains('verify flutter_app'));
      expect(lines, contains('verify passed'));
    });

    test('fails when the mounted widget test fails', () async {
      writePubspec('''
name: flutter_app
dependencies:
  flutter:
    sdk: flutter
''');
      Directory(p.join(project.path, 'test')).createSync();
      command = VerifyCommand(
        process: runnerFor(<String, int>{'test': 1}),
        log: lines.add,
      );

      final code = await command.verifyProject(project.path, strict: false);

      expect(code, isNonZero);
      expect(lines, isNot(contains('verify passed')));
    });
  });

  group('no test/ directory is skipped, not failed', () {
    test('reports skipped and exits 0', () async {
      writePubspec('''
name: flutter_app
dependencies:
  flutter:
    sdk: flutter
''');
      command = VerifyCommand(
        process: runnerFor(<String, int>{}),
        log: lines.add,
      );

      final code = await command.verifyProject(project.path, strict: false);

      expect(code, 0);
      expect(lines, contains('  skipped: no test/ directory'));
      // The test step never ran — only pub get + analyze.
      expect(calls, <String>['flutter pub get', 'flutter analyze']);
    });

    test('exits 3 under --strict', () async {
      writePubspec('''
name: flutter_app
dependencies:
  flutter:
    sdk: flutter
''');
      command = VerifyCommand(
        process: runnerFor(<String, int>{}),
        log: lines.add,
      );

      final code = await command.verifyProject(project.path, strict: true);

      expect(code, 3);
      expect(lines, contains('  skipped: no test/ directory'));
    });
  });

  group('non-Flutter package still runs dart test', () {
    test('uses the dart driver', () async {
      writePubspec('''
name: pure_dart
environment:
  sdk: ^3.11.0
''');
      Directory(p.join(project.path, 'test')).createSync();
      command = VerifyCommand(
        process: runnerFor(<String, int>{}),
        log: lines.add,
      );

      final code = await command.verifyProject(project.path, strict: false);

      expect(code, 0);
      expect(calls, <String>['dart pub get', 'dart analyze', 'dart test']);
    });
  });

  group('Flutter detection edge cases (issue #2359)', () {
    test('commented dependency headings still select flutter', () async {
      writePubspec('''
name: flutter_app
dependencies: # SDK
  flutter:
    sdk: flutter
''');
      Directory(p.join(project.path, 'test')).createSync();
      command = VerifyCommand(
        process: runnerFor(<String, int>{}),
        log: lines.add,
      );

      final code = await command.verifyProject(project.path, strict: false);

      expect(code, 0);
      expect(calls, <String>[
        'flutter pub get',
        'flutter analyze',
        'flutter test',
      ]);
    });

    test('flutter_test under dependencies selects flutter', () async {
      writePubspec('''
name: flutter_app
dependencies:
  flutter_test:
    sdk: flutter
''');
      Directory(p.join(project.path, 'test')).createSync();
      command = VerifyCommand(
        process: runnerFor(<String, int>{}),
        log: lines.add,
      );

      final code = await command.verifyProject(project.path, strict: false);

      expect(code, 0);
      expect(calls, <String>[
        'flutter pub get',
        'flutter analyze',
        'flutter test',
      ]);
    });
  });

  group('nonzero results print a remediation fix line (issue #2359)', () {
    test('a failing suite logs a --> fix: line', () async {
      writePubspec('''
name: pure_dart
environment:
  sdk: ^3.11.0
''');
      Directory(p.join(project.path, 'test')).createSync();
      command = VerifyCommand(
        process: runnerFor(<String, int>{'test': 1}),
        log: lines.add,
      );

      final code = await command.verifyProject(project.path, strict: false);

      expect(code, isNonZero);
      expect(
        lines.any((l) => l.startsWith('--> fix:')),
        isTrue,
        reason: 'expected a --> fix: remediation line, got $lines',
      );
    });

    test('strict mode without a suite logs a --> fix: line', () async {
      writePubspec('''
name: pure_dart
environment:
  sdk: ^3.11.0
''');
      command = VerifyCommand(
        process: runnerFor(<String, int>{}),
        log: lines.add,
      );

      final code = await command.verifyProject(project.path, strict: true);

      expect(code, 3);
      expect(lines.any((l) => l.startsWith('--> fix:')), isTrue);
    });
  });
}
