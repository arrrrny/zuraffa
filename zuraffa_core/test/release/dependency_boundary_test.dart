import 'dart:convert';
import 'dart:io';

import 'package:test/test.dart';

/// Enforces the `zuraffa_core` dependency boundary (issue #2260).
///
/// The kernel's whole contract is its dependency list: it is the hand-written
/// runtime substrate that "builds anything", so it must carry ZERO tool-time
/// dependencies of its OWN. Two things are pinned here:
///
///   1. No forbidden package is a DIRECT dependency (pubspec / direct edges).
///   2. No forbidden package is imported by the kernel's own `lib/**` source.
///
/// A whole transitive-graph ban is NOT asserted: the kernel legitimately
/// depends on `zorphy`, which transitively pulls `analyzer`/`glob`/etc. as ITS
/// tool-time graph. That is zorphy's boundary, not the kernel's — the kernel
/// never imports those packages (check 2 proves it), so no tool-time code is
/// compiled into a consumer of `zuraffa_core`.
void main() {
  // The tool-time / app-surface packages the kernel must never depend on,
  // verbatim from the issue's "What stays OUT" list.
  const forbidden = <String>{
    'analyzer',
    'code_builder',
    'dart_style',
    'build_runner',
    'vm_service',
    'hive_ce',
    'get_it',
    'http',
    'args',
    'yaml',
    'glob',
    'archive',
  };

  test('pubspec and lock pin zorphy packages to hosted 3.0.2', () {
    final pubspec = File('pubspec.yaml').readAsStringSync();
    expect(pubspec, contains('  zorphy: ^3.0.2'));
    expect(pubspec, contains('  zorphy_annotation: ^3.0.2'));

    final lock = File('pubspec.lock').readAsStringSync();
    for (final package in ['zorphy', 'zorphy_annotation']) {
      // Scope the version/source assertions to THIS package's block so a
      // split resolution (one package at 3.0.2, the other drifted) fails.
      final block =
          RegExp(
            '^  $package:\\n((?:    .*\\n?)*)',
            multiLine: true,
          ).firstMatch(lock)?.group(1) ??
          '';
      expect(block, isNotEmpty, reason: '$package lock entry');
      expect(
        block,
        contains('version: "3.0.2"'),
        reason: '$package lock version',
      );
      expect(block, contains('source: hosted'), reason: '$package lock source');
    }
  });

  test('no forbidden package is a direct dependency', () {
    final result = Process.runSync('dart', ['pub', 'deps', '--json']);
    expect(
      result.exitCode,
      equals(0),
      reason: 'dart pub deps failed:\n${result.stderr}',
    );

    final decoded = jsonDecode(result.stdout as String) as Map<String, dynamic>;
    final packages = (decoded['packages'] as List<dynamic>)
        .cast<Map<String, dynamic>>();
    final self = packages.firstWhere((p) => p['name'] == 'zuraffa_core');
    final direct = (self['directDependencies'] as List<dynamic>)
        .cast<String>()
        .toSet();

    final offenders = direct.intersection(forbidden).toList()..sort();
    expect(
      offenders,
      isEmpty,
      reason:
          'zuraffa_core declares a forbidden tool-time DIRECT dependency: '
          '${offenders.join(', ')}. The kernel deps are exactly zorphy, '
          'zorphy_annotation, meta, logging (+ path for FileSystem/WAL joins).',
    );
  });

  test('the kernel source imports no forbidden package', () {
    final libDir = Directory('lib');
    final offenders = <String>{};
    for (final file in libDir.listSync(recursive: true)) {
      if (file is! File || !file.path.endsWith('.dart')) continue;
      for (final line in file.readAsLinesSync()) {
        final m = RegExp(r"^import 'package:([a-z0-9_]+)/").firstMatch(line);
        if (m != null && forbidden.contains(m.group(1))) {
          offenders.add('${file.path}: ${m.group(1)}');
        }
      }
    }
    expect(
      offenders.toList()..sort(),
      isEmpty,
      reason:
          'The kernel source imports a forbidden tool-time package '
          '(zero tool-time deps is the contract):\n${offenders.join('\n')}',
    );
  });

  test('the declared direct dependencies are within the kernel allowlist', () {
    final pubspec = File('pubspec.yaml').readAsStringSync();
    final allowedDirect = <String>{
      'zorphy',
      'zorphy_annotation',
      'meta',
      'logging',
      'path',
    };
    final depsBlock =
        RegExp(
          r'^dependencies:\s*\n((?:[ \t]+.*\n?)*)',
          multiLine: true,
        ).firstMatch(pubspec)?.group(1) ??
        '';
    final declared = <String>{};
    for (final line in depsBlock.split('\n')) {
      final m = RegExp(r'^  ([a-z0-9_]+):').firstMatch(line);
      if (m != null) declared.add(m.group(1)!);
    }
    final stray = declared.difference(allowedDirect);
    expect(
      stray,
      isEmpty,
      reason:
          'zuraffa_core declares a direct dependency outside the kernel '
          'allowlist: ${stray.join(', ')}. The kernel deps are exactly '
          'zorphy, zorphy_annotation, meta, logging (+ path).',
    );
  });
}
