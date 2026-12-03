// The no-`Impl` naming sweep over the GENERATED Layer 3 package (ZFA-001,
// arrrrny/zuraffa#2325; policy: issue #2196).
//
// `zfa` must never emit a class or file name carrying the `*Impl`
// anti-pattern. The repo-wide gate (`test/core/no_impl_naming_scan_test.dart`)
// holds the hand-written tree to the rule; this release gate holds the
// EMITTER'S OUTPUT to the same rule, so a generator regression that starts
// emitting `FooImpl` fails the release even when every hand-written file is
// clean. It scans `zuraffa/lib/**` — the package `zfa self-host emit` owns —
// with the two detectors the repo gate defines:
//   A. a class declaration whose name ends in `Impl` — `class\s+\w*Impl\b`.
//   B. a `.dart` file whose basename carries `impl` as a snake_case token
//      (`(^|_)impl(_|\.)`); `implementation_generator.dart` does not match.
//
// The sweep refuses to pass vacuously: a missing or empty `zuraffa/lib/`
// means the scaffold has not been emitted, which is a failure, not a green.
library;

import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:test/test.dart';

/// The generated package the emitter owns, relative to the repo root.
const String kGeneratedPackage = 'zuraffa';

/// A class declaration whose name ends in `Impl`; `\b` spares
/// `Implementation…`.
final RegExp _implClassDecl = RegExp(r'class\s+\w*Impl\b');

/// A basename carrying `impl` as a snake_case token.
final RegExp _implFileToken = RegExp(r'(^|_)impl(_|\.)');

void main() {
  late List<File> dartFiles;

  setUpAll(() {
    final lib = Directory(p.join(kGeneratedPackage, 'lib'));
    dartFiles = lib.existsSync()
        ? lib
              .listSync(recursive: true)
              .whereType<File>()
              .where((f) => f.path.endsWith('.dart'))
              .toList()
        : const <File>[];
  });

  test('the generated package lib/ exists and is non-empty (emitted)', () {
    expect(
      dartFiles,
      isNotEmpty,
      reason:
          'no .dart files under $kGeneratedPackage/lib/ — the scaffold has '
          'not been emitted (run `dart run zuraffa_codegen:zfa self-host '
          'emit --zuraffa $kGeneratedPackage ...`)',
    );
  });

  test('no emitted class name ends in Impl', () {
    final offenders = <String>[];
    for (final file in dartFiles) {
      final source = file.readAsStringSync();
      if (_implClassDecl.hasMatch(source)) offenders.add(file.path);
    }
    expect(
      offenders,
      isEmpty,
      reason:
          'emitted classes with the *Impl anti-pattern: $offenders — the '
          'emitter must use role-descriptive names (issue #2196)',
    );
  });

  test('no emitted .dart basename carries impl as a token', () {
    final offenders = dartFiles
        .where((f) => _implFileToken.hasMatch(p.basename(f.path)))
        .map((f) => f.path)
        .toList();
    expect(
      offenders,
      isEmpty,
      reason:
          'emitted file names carrying the impl token: $offenders '
          '(issue #2196)',
    );
  });
}
