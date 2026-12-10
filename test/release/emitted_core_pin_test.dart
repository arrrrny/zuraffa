// Issue #2388: `zuraffa` is an emitted Layer 3 facade, so the
// `zuraffa_core` it resolves against MUST be the core it was emitted from.
// A caret constraint (`^8.0.0-dev.N`) lets `dart pub get` pair the facade
// with a newer core whose interface it does not implement, and the failure
// is a COMPILE error in the consumer, not an analyze finding here. This
// suite pins the invariant: the locked core version equals every emitted
// facade file's `source:zuraffa_core@` stamp under `lib/` (files emitted
// outside it, such as `test/smoke_test.dart`, are re-emitted by
// zuraffa_codegen and are not scanned here), and the declared constraint is
// the locked core exactly (no caret, range or `any` that can drift onto the
// next dev release).
import 'dart:io';

import 'package:test/test.dart';

void main() {
  final root = Directory.current.path;

  String read(String path) => File('$root/$path').readAsStringSync();

  /// The `zuraffa_core` version `pubspec.lock` resolved.
  String lockedCoreVersion() {
    final lines = read('pubspec.lock').split('\n');
    final start = lines.indexOf('  zuraffa_core:');
    expect(start, isNot(-1), reason: 'pubspec.lock has no zuraffa_core entry');
    for (final line in lines.skip(start + 1)) {
      final match = RegExp(r'^    version: "([^"]+)"').firstMatch(line);
      if (match != null) return match.group(1)!;
      if (!line.startsWith('    ')) break;
    }
    fail('pubspec.lock zuraffa_core entry has no version line');
  }

  /// The core version(s) the committed facade under `lib/` was emitted from,
  /// read from the `proof.v2` stamp every emitted facade file carries.
  Set<String> emittedCoreVersions() {
    final stamp = RegExp(r'source:zuraffa_core@([0-9A-Za-z.+-]+)');
    final versions = <String>{};
    for (final entity in Directory('$root/lib').listSync(recursive: true)) {
      if (entity is! File || !entity.path.endsWith('.dart')) continue;
      final match = stamp.firstMatch(entity.readAsStringSync());
      if (match != null) versions.add(match.group(1)!);
    }
    expect(
      versions,
      isNotEmpty,
      reason: 'no emitted file carries a core stamp',
    );
    return versions;
  }

  test('the resolved zuraffa_core is the core the facade was emitted from', () {
    expect(emittedCoreVersions(), {lockedCoreVersion()});
  });

  test('the zuraffa_core constraint is exact', () {
    final pubspec = read('pubspec.yaml');
    final match = RegExp(
      r'^  zuraffa_core: (\S+)$',
      multiLine: true,
    ).firstMatch(pubspec);
    expect(match, isNotNull, reason: 'pubspec.yaml has no zuraffa_core entry');
    final declared = match!.group(1)!.replaceAll('"', '').replaceAll("'", '');
    expect(
      declared,
      lockedCoreVersion(),
      reason: 'the declared pin must be the core the facade resolved',
    );
  });
}
