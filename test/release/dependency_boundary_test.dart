import 'dart:io';

import 'package:test/test.dart';
import 'package:yaml/yaml.dart';

/// ZFA-001 (arrrrny/zuraffa#2325) — the Layer 3 runtime dependency boundary.
///
/// The generated `zuraffa` package (emitted by `zuraffa_codegen`'s
/// `zfa self-host emit` into `zuraffa/`) must depend on the Layer 3 runtime
/// set ONLY: `zuraffa_core, hive_ce, sqlite3, get_it, uuid, crypto,
/// zorphy_annotation` (the last added in ZFA-002 to surface the `@Zorphy*`
/// archetype annotations through the curated barrel). No
/// tool-time package (`analyzer`, `code_builder`, `dart_style`, `args`,
/// `vm_service`, `build_runner`) and no Flutter package (`flutter`,
/// `go_router`) may appear as a runtime dependency — those belong to Layer 2
/// (`zuraffa_codegen`) or to the Flutter consumer, never to the pure-Dart
/// runtime facade.
///
/// The test reads the package's OWN `pubspec.yaml` and never trusts a
/// hardcoded allowlist wider than the issue's.
void main() {
  const runtimeAllowlist = <String>{
    'zuraffa_core',
    'hive_ce',
    'sqlite3',
    'get_it',
    'uuid',
    'crypto',
    // ZFA-002 (arrrrny/zuraffa#2326): the curated facade barrel re-exports the
    // `@Zorphy*` v3 archetype annotations, so `zorphy_annotation` is a genuine
    // Layer 3 runtime dependency, not a tool-time package.
    'zorphy_annotation',
  };

  /// Tool-time packages the boundary bans from the runtime dependency set.
  const bannedToolTime = <String>{
    'analyzer',
    'code_builder',
    'dart_style',
    'args',
    'vm_service',
    'build',
    'build_runner',
    'glob',
    'yaml',
    'path',
    'meta',
    'zorphy',
  };

  /// Flutter-concern packages the boundary bans from the pure-Dart runtime.
  const bannedFlutter = <String>{'flutter', 'go_router'};

  group('dependency boundary (ZFA-001)', () {
    late File pubspecFile;
    late Map<dynamic, dynamic> pubspec;

    setUpAll(() {
      pubspecFile = File('zuraffa/pubspec.yaml');
      expect(
        pubspecFile.existsSync(),
        isTrue,
        reason:
            'zuraffa/pubspec.yaml is missing — the greenfield scaffold has '
            'not been emitted yet (run `dart run zuraffa_codegen:zfa '
            'self-host emit --zuraffa zuraffa ...`)',
      );
      pubspec =
          loadYaml(pubspecFile.readAsStringSync()) as Map<dynamic, dynamic>;
    });

    test('root pubspec and lock pin zorphy to hosted 3.0.2', () {
      final pubspec = File('pubspec.yaml').readAsStringSync();
      expect(pubspec, contains('  zorphy: ^3.0.2'));
      expect(pubspec, contains('  zorphy_annotation: ^3.0.2'));

      final lock = loadYaml(File('pubspec.lock').readAsStringSync()) as Map;
      final packages = lock['packages'] as Map;
      for (final package in ['zorphy', 'zorphy_annotation']) {
        final entry = packages[package] as Map?;
        expect(entry, isNotNull, reason: '$package lock entry');
        expect(entry!['version'], '3.0.2', reason: '$package lock version');
        expect(entry['source'], 'hosted', reason: '$package lock source');
      }
    });

    test('declares exactly the Layer 3 runtime dependency set', () {
      final deps =
          (pubspec['dependencies'] as Map?)?.keys.toSet() ?? <String>{};
      expect(
        deps,
        equals(runtimeAllowlist),
        reason:
            'runtime dependencies must be exactly $runtimeAllowlist; '
            'got $deps',
      );
    });

    test('pins zuraffa_core to the hosted dev.3 release', () {
      final deps = pubspec['dependencies'] as Map<dynamic, dynamic>;
      expect(deps['zuraffa_core'], '^8.0.0-dev.3');
      expect(pubspec.containsKey('dependency_overrides'), isFalse);

      final coreConstraint = deps['zuraffa_core'];
      expect(coreConstraint is String, isTrue);
      final constraint = coreConstraint as String;
      expect(constraint, isNot(contains('git')));
      expect(constraint, isNot(contains('path')));
    });

    test('bans tool-time packages from the runtime set', () {
      final deps =
          (pubspec['dependencies'] as Map?)?.keys.toSet() ?? <String>{};
      final offenders = deps.where(bannedToolTime.contains).toList()..sort();
      expect(
        offenders,
        isEmpty,
        reason:
            'tool-time packages leaked into the runtime boundary: $offenders '
            '— they belong in Layer 2 / dev_dependencies',
      );
    });

    test('bans Flutter packages from the pure-Dart runtime', () {
      final deps =
          (pubspec['dependencies'] as Map?)?.keys.toSet() ?? <String>{};
      final offenders = deps.where(bannedFlutter.contains).toList()..sort();
      expect(
        offenders,
        isEmpty,
        reason: 'Flutter-concern packages in the pure-Dart runtime: $offenders',
      );
    });

    test('no dependency_overrides section in the generated package', () {
      expect(
        pubspec.containsKey('dependency_overrides'),
        isFalse,
        reason:
            'the generated package must resolve from published packages, '
            'never path overrides',
      );
    });
  });
}
