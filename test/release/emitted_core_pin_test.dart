// zci-manifest-check: ignore-file
// This test holds the proof.v2 stamp pattern as a regex (data, not a stamp);
// scanning it would mistake the regex for a version stamp. The stamped
// emitted files live in lib/ and remain fully scanned.
// Issue #2388: `zuraffa` is an emitted Layer 3 facade, so the
// `zuraffa_core` it resolves against MUST be the core it was emitted from.
// This suite pins that invariant two ways: the locked core version equals
// every emitted file's `zuraffa_core` version stamp anywhere in the tree
// (hidden directories and build outputs are skipped), and the declared
// constraint's FLOOR is the locked version — whatever shape the constraint
// takes. The emitter writes a range anchored at that floor
// (`>=8.0.0-dev.37 <9.0.0`, zuraffa_codegen#591); a caret (`^8.0.0-dev.N`) and
// the exact pin are floor-equivalent and equally accepted, while `any` and a
// range flooring elsewhere are rejected.
//
// Why the floor, and not the exact pin: the pin the facade used to declare
// (`zuraffa_core: 8.0.0-dev.N`) made the facade unsatisfiable beside every
// library that depends on `zuraffa_core: ^8.0.0-dev.N` in one solve, which is
// exactly the deadlock #591 removed — a published facade on dev.N could not
// co-resolve with a kernel on dev.N+1, while a kernel on dev.N+1 was required
// to emit that facade. The floor keeps this tree's constraint, lock and
// emitted stamps agreeing by construction without imposing that conflict.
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

/// The lower bound a `zuraffa_core` constraint names: `8.0.0-dev.22` for the
/// exact pin, `^8.0.0-dev.22` for a caret, and `8.0.0-dev.22` for the emitter's
/// range `>=8.0.0-dev.22 <9.0.0`. `any`, a range whose lower bound is not the
/// core the facade was emitted from, and any other form are rejected because
/// they can resolve a core the facade was never emitted for.
String constraintFloor(String constraint) {
  final value = constraint.replaceAll('"', '').replaceAll("'", '').trim();
  if (value.startsWith('^')) return value.substring(1);
  final range = RegExp(r'^>=\s*(\S+)\s+<\s*\S+$').firstMatch(value);
  if (range != null) return range.group(1)!;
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
    final stamp = RegExp(
      r'source:zuraffa'
      r'_core@([0-9A-Za-z.+-]+)',
    );
    final versions = <String>{};
    void scan(Directory dir) {
      for (final entity in dir.listSync()) {
        final name = entity.path.split(Platform.pathSeparator).last;
        if (entity is Directory) {
          // Build outputs and hidden directories (.dart_tool, .git, ...)
          // hold no committed source.
          if (name.startsWith('.') || name == 'build') continue;
          // tool/zfa_self_host_gate/zuraffa_flutter is a separate vendored
          // self-host fixture (emitted from dev.72; re-emit tracked in #2731),
          // not part of the root facade package — excluded from this root
          // core-pin scan until re-emitted to dev.75.
          if (entity.path.endsWith(
            '${Platform.pathSeparator}tool${Platform.pathSeparator}zfa_self_host_gate${Platform.pathSeparator}zuraffa_flutter',
          )) {
            continue;
          }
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
    // The whole value, not one whitespace-delimited token: the emitter quotes a
    // range (`'>=8.0.0-dev.37 <9.0.0'`), which a `(\S+)` capture cannot read.
    final match = RegExp(
      r'^  zuraffa_core: (.+)$',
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

    test('floors the emitted range at the core the facade resolved', () {
      final lock = lockedCoreVersion();
      final major = int.parse(lock.split('.').first);
      expect(constraintFloor('>=$lock <${major + 1}.0.0'), lock);
    });

    test('a range flooring elsewhere is not the locked core', () {
      // The emitter anchors the range's lower bound at the core it emitted the
      // facade from (zuraffa_codegen#591). A range flooring anywhere else can
      // resolve a core the facade was never emitted for, so it fails the
      // invariant asserted above even though it parses.
      final floor = constraintFloor('>=8.0.0-dev.36 <9.0.0');
      expect(floor, '8.0.0-dev.36');
      expect(floor, isNot(lockedCoreVersion()));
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
