// Issue #2388: `zuraffa` is an emitted Layer 3 facade, so the
// `zuraffa_core` it resolves against MUST be the core it was emitted from.
// This suite pins that invariant two ways: the locked core version equals
// every emitted file's `source:zuraffa_core@` stamp anywhere in the tree
// (hidden directories and build outputs are skipped), and the declared
// constraint's floor IS the locked version, so the emitter may write either
// the exact pin or a caret anchored at it while a range or `any` is rejected.
//
// Residual drift, a documented limitation rather than something this suite
// rejects: a caret anchored at the lock (`^8.0.0-dev.N`) still lets
// `dart pub get` pair the facade with a newer core in a consumer that
// resolves without this lockfile (`8.0.0-dev.23` is published; `dart pub
// outdated` reports it), and the failure there is a COMPILE error in the
// consumer, not an analyze finding here. Pinning the floor to the lock does
// not prevent that consumer-facing failure; it keeps this tree's constraint,
// lock and emitted stamps agreeing by construction.
import 'dart:io';

import 'package:test/test.dart';

/// The lower bound a `zuraffa_core` constraint names: `8.0.0-dev.22` for both
/// the exact pin and `^8.0.0-dev.22`. Any other form (a range such as
/// `8.0.0-dev.22 <9.0.0`, `any`, …) is rejected because it can resolve a core
/// the facade was never emitted for.
String constraintFloor(String constraint) {
  final value = constraint.replaceAll('"', '').replaceAll("'", '').trim();
  if (value.startsWith('^')) return value.substring(1);
  if (RegExp(r'^\d+\.\d+\.\d+(?:[-+][0-9A-Za-z.-]+)?$').hasMatch(value)) {
    return value;
  }
  fail('unsupported zuraffa_core constraint: $value');
}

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

  /// The core version(s) the committed tree was emitted from, read from the
  /// `proof.v2` stamp every codegen-emitted file carries.
  Set<String> emittedCoreVersions() {
    final stamp = RegExp(r'source:zuraffa_core@([0-9A-Za-z.+-]+)');
    final versions = <String>{};
    void scan(Directory dir) {
      for (final entity in dir.listSync()) {
        final name = entity.path.split(Platform.pathSeparator).last;
        if (entity is Directory) {
          // Build outputs and hidden directories (.dart_tool, .git, ...)
          // hold no committed source.
          if (name.startsWith('.') || name == 'build') continue;
          scan(entity);
        } else if (entity is File && entity.path.endsWith('.dart')) {
          final match = stamp.firstMatch(entity.readAsStringSync());
          if (match != null) versions.add(match.group(1)!);
        }
      }
    }

    scan(Directory(root));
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

  test('the zuraffa_core constraint resolves from the locked core', () {
    final pubspec = read('pubspec.yaml');
    final match = RegExp(
      r'^  zuraffa_core: (\S+)$',
      multiLine: true,
    ).firstMatch(pubspec);
    expect(match, isNotNull, reason: 'pubspec.yaml has no zuraffa_core entry');
    expect(
      constraintFloor(match!.group(1)!),
      lockedCoreVersion(),
      reason: 'the constraint floor must be the core the facade resolved',
    );
  });

  group('constraintFloor', () {
    test('anchors a caret at its base version', () {
      expect(constraintFloor('^8.0.0-dev.22'), '8.0.0-dev.22');
    });

    test('keeps an exact pin', () {
      expect(constraintFloor('8.0.0-dev.22'), '8.0.0-dev.22');
    });

    test('rejects a range', () {
      expect(
        () => constraintFloor('>=8.0.0-dev.22 <9.0.0'),
        throwsA(isA<TestFailure>()),
      );
    });

    test('rejects a bare lower-bound range', () {
      expect(
        () => constraintFloor('8.0.0-dev.22 <9.0.0'),
        throwsA(isA<TestFailure>()),
      );
    });

    test('rejects any', () {
      expect(() => constraintFloor('any'), throwsA(isA<TestFailure>()));
    });
  });
}
