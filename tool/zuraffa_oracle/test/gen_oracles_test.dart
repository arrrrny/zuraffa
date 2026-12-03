import 'dart:io';

import 'package:test/test.dart';

import '../gen_oracles.dart';

/// Kills the gen_oracles.dart mutants by driving each pure function
/// (adapterFiles filter+sort, capabilityOf, classNameFor, oracleSource,
/// generate write) and pinning exact outputs.
void main() {
  group('gen_oracles', () {
    late Directory root;

    setUp(() {
      root = Directory.systemTemp.createTempSync('zfa_gen_oracles_');
    });

    tearDown(() {
      if (root.existsSync()) root.deleteSync(recursive: true);
    });

    test('adapterFiles filters non-adapters and sorts by path', () {
      final caps = Directory('${root.path}/caps')..createSync();
      File('${caps.path}/session_adapter.dart').writeAsStringSync('// a');
      File('${caps.path}/app_update_adapter.dart').writeAsStringSync('// b');
      File('${caps.path}/helper.dart').writeAsStringSync('// no');

      final names = adapterFiles(
        caps,
      ).map((f) => f.path.split('/').last).toList();
      expect(names, <String>[
        'app_update_adapter.dart',
        'session_adapter.dart',
      ]);
    });

    test('capabilityOf strips .dart and _adapter', () {
      expect(capabilityOf(File('/x/app_update_adapter.dart')), 'app_update');
      expect(capabilityOf(File('/x/i18n_adapter.dart')), 'i18n');
    });

    test('classNameFor derives the fixed capability->class name', () {
      expect(classNameFor('app_update'), 'ZfaAppUpdateAdapter');
      expect(classNameFor('i18n'), 'ZfaI18nAdapter');
      expect(classNameFor('session'), 'ZfaSessionAdapter');
    });

    test('oracleSource pins the capability and class', () {
      final src = oracleSource('app_update', 'ZfaAppUpdateAdapter');
      expect(src, contains('capabilities/app_update_adapter.dart'));
      expect(src, contains('final class ZfaAppUpdateAdapter'));
      expect(src, contains('the `app_update` capability'));
    });

    test('generate writes one oracle per adapter and returns the paths', () {
      final oracleRoot = Directory('${root.path}/tool/zuraffa_oracle')
        ..createSync(recursive: true);
      final caps = Directory('${root.path}/zuraffa/lib/src/capabilities')
        ..createSync(recursive: true);
      File('${caps.path}/session_adapter.dart').writeAsStringSync('// a');
      File('${caps.path}/app_update_adapter.dart').writeAsStringSync('// b');

      final written = generate(oracleRoot);

      expect(written, hasLength(2));
      // Exact written path (app_update sorts first) pins the join + return.
      expect(
        written.first.replaceAll(r'\', '/'),
        endsWith('/zuraffa/test/capabilities/app_update_adapter_test.dart'),
      );
      final outDir = Directory('${root.path}/zuraffa/test/capabilities');
      final files =
          outDir
              .listSync()
              .whereType<File>()
              .map((f) => f.path.split('/').last)
              .toList()
            ..sort();
      expect(files, <String>[
        'app_update_adapter_test.dart',
        'session_adapter_test.dart',
      ]);
      final appUpdate = File(
        '${outDir.path}/app_update_adapter_test.dart',
      ).readAsStringSync();
      expect(appUpdate, contains('final class ZfaAppUpdateAdapter'));
      expect(appUpdate, contains('capabilities/app_update_adapter.dart'));
      expect(
        File('${outDir.path}/session_adapter_test.dart').readAsStringSync(),
        contains('final class ZfaSessionAdapter'),
      );
    });

    test('generate logs each written oracle to stdout', () {
      final oracleRoot = Directory('${root.path}/tool/zuraffa_oracle')
        ..createSync(recursive: true);
      File(
        '${oracleRoot.path}/gen_oracles.dart',
      ).writeAsStringSync(genOraclesSource);
      final caps = Directory('${root.path}/zuraffa/lib/src/capabilities')
        ..createSync(recursive: true);
      File('${caps.path}/app_update_adapter.dart').writeAsStringSync('// a');

      final result = Process.runSync('dart', [
        'run',
        'gen_oracles.dart',
      ], workingDirectory: oracleRoot.path);

      expect(result.exitCode, 0, reason: '${result.stdout}\n${result.stderr}');
      expect(
        result.stdout.toString(),
        contains('wrote app_update_adapter_test.dart (ZfaAppUpdateAdapter)'),
      );
    });

    test('generate on an empty capabilities dir writes nothing', () {
      final oracleRoot = Directory('${root.path}/tool/zuraffa_oracle')
        ..createSync(recursive: true);
      Directory(
        '${root.path}/zuraffa/lib/src/capabilities',
      ).createSync(recursive: true);

      final written = generate(oracleRoot);

      expect(written, isEmpty);
      expect(
        Directory('${root.path}/zuraffa/test/capabilities').listSync(),
        isEmpty,
      );
    });

    test('generate keeps an already-authored oracle and logs it', () {
      final oracleRoot = Directory('${root.path}/tool/zuraffa_oracle')
        ..createSync(recursive: true);
      File(
        '${oracleRoot.path}/gen_oracles.dart',
      ).writeAsStringSync(genOraclesSource);
      final caps = Directory('${root.path}/zuraffa/lib/src/capabilities')
        ..createSync(recursive: true);
      File('${caps.path}/app_update_adapter.dart').writeAsStringSync('// a');
      // A hand-authored oracle already exists: the seeder must leave it
      // byte-for-byte untouched and report the keep, never clobber it.
      final outDir = Directory('${root.path}/zuraffa/test/capabilities')
        ..createSync(recursive: true);
      final existing = File('${outDir.path}/app_update_adapter_test.dart');
      const authored = '// HAND-AUTHORED — do not regenerate over me\n';
      existing.writeAsStringSync(authored);

      final result = Process.runSync('dart', [
        'run',
        'gen_oracles.dart',
      ], workingDirectory: oracleRoot.path);

      expect(result.exitCode, 0, reason: '${result.stdout}\n${result.stderr}');
      expect(
        result.stdout.toString(),
        contains('kept app_update_adapter_test.dart (already authored)'),
      );
      expect(existing.readAsStringSync(), authored);
    });
  });
}

/// The generator source, read from the real file so the subprocess runs
/// the exact code under test.
final genOraclesSource = File(
  Directory.current.path.endsWith('test')
      ? '${Directory.current.path}/../gen_oracles.dart'
      : '${Directory.current.path}/gen_oracles.dart',
).readAsStringSync();
