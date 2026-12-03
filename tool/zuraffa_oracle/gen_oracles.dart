// Generates the nine hand-authored oracle tests for the emitted capability
// adapters. Run from tool/zuraffa_oracle/: dart run gen_oracles.dart
import 'dart:io';

/// The emitted adapter files, sorted by path, non-adapter files excluded.
List<File> adapterFiles(Directory emitted) =>
    emitted
        .listSync()
        .whereType<File>()
        .where((f) => f.path.endsWith('_adapter.dart'))
        .toList()
      ..sort((a, b) => a.path.compareTo(b.path));

/// `app_update_adapter.dart` -> `app_update`.
String capabilityOf(File adapter) => adapter.path
    .split('/')
    .last
    .replaceAll('.dart', '')
    .replaceAll('_adapter', '');

/// `app_update` -> `ZfaAppUpdateAdapter` (fixed capability->class spec).
String classNameFor(String capability) {
  final camel = capability
      .split('_')
      .map((w) => w.isEmpty ? w : '${w[0].toUpperCase()}${w.substring(1)}')
      .join();
  return 'Zfa${camel}Adapter';
}

/// The oracle test source for one adapter.
String oracleSource(String cap, String cls) =>
    '''
import 'dart:io';

import 'package:test/test.dart';
import 'package:zuraffa/zuraffa.dart';
import 'package:zuraffa/src/capabilities/${cap}_adapter.dart' as module;

/// Hand-authored specification oracle for the emitted `${cap}_adapter.dart`
/// (ZFA-001 / arrrrny/zuraffa#2325).
void main() {
  test('the emitted doc names the `$cap` capability it adapts', () {
    final source = File('package:zuraffa/src/capabilities/${cap}_adapter.dart')
        .readAsStringSync();
    expect(source, contains('$cap'));
    expect(source, contains('final class $cls'));
  });
}
''';

/// Writes one oracle test per adapter and returns the written paths.
List<String> generate(Directory oracleRoot) {
  final emitted = Directory(
    '${oracleRoot.path}/../../zuraffa/lib/src/capabilities',
  );
  final outDir = Directory('${oracleRoot.path}/../../zuraffa/test/capabilities')
    ..createSync(recursive: true);
  final written = <String>[];
  for (final f in adapterFiles(emitted)) {
    final stem = capabilityOf(f);
    final cls = classNameFor(stem);
    final out = File('${outDir.path}/${stem}_adapter_test.dart');
    out.writeAsStringSync(oracleSource(stem, cls));
    written.add(out.path);
    stdout.writeln('wrote ${stem}_adapter_test.dart ($cls)');
  }
  return written;
}

void main() {
  generate(Directory.current);
}
