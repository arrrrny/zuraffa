// Release-gate: the kernel's runtime dependency set is allowlisted.
//
// Issue #2259 (Layer 1 — `zuraffa_core`) forbids these tool-time / heavy
// packages from the kernel's runtime `pubspec.yaml` dependencies. The kernel
// imports only `zorphy` (+ `meta`, `logging` at most). This test parses the
// package's own pubspec and fails if any forbidden package appears as a
// runtime dependency.
//
// It is the package-level analogue of zorphy's zero-`StringBuffer` rule: a
// forbidden dependency cannot sneak in unnoticed.

import 'dart:io';

import 'package:test/test.dart';

/// Packages the kernel must NOT depend on at runtime (issue #2259).
const forbiddenRuntimeDeps = <String>{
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

/// Minimal top-level-key reader for a pubspec: returns the indented child
/// keys under a top-level `key:` block. Avoids a YAML dependency (which is
/// itself forbidden) by exploiting pubspec's two-space indentation.
Map<String, String> _topLevelBlock(String pubspec, String key) {
  final out = <String, String>{};
  final lines = pubspec.split('\n');
  var inBlock = false;
  for (final line in lines) {
    if (line == '$key:') {
      inBlock = true;
      continue;
    }
    if (inBlock) {
      if (line.isEmpty) continue;
      // A non-indented, non-comment line ends the block.
      if (!line.startsWith(' ') && !line.startsWith('#')) break;
      final trimmed = line.trim();
      if (trimmed.startsWith('#')) continue;
      final colon = trimmed.indexOf(':');
      if (colon == -1) continue;
      final name = trimmed.substring(0, colon).trim();
      final value = trimmed.substring(colon + 1).trim();
      out[name] = value;
    }
  }
  return out;
}

void main() {
  group('kernel runtime dependency allowlist', () {
    late String pubspec;

    setUpAll(() {
      // This test runs from the zuraffa_core package root.
      pubspec = File('pubspec.yaml').readAsStringSync();
    });

    test('pubspec.yaml exists at the package root', () {
      expect(pubspec, isNotEmpty);
    });

    test('no forbidden package is a runtime dependency', () {
      final deps = _topLevelBlock(pubspec, 'dependencies');
      final offending = deps.keys
          .where(forbiddenRuntimeDeps.contains)
          .toList(growable: false);
      expect(
        offending,
        isEmpty,
        reason: 'zuraffa_core must not depend at runtime on: $offending',
      );
    });

    test('zorphy is a runtime dependency', () {
      final deps = _topLevelBlock(pubspec, 'dependencies');
      expect(deps.containsKey('zorphy'), isTrue);
    });

    test('forbidden packages may still appear as dev_dependencies', () {
      // The allowlist governs the runtime graph only; a release-gate test
      // runner legitimately uses `test`. This guards against an over-eager
      // future edit that moves the check to dev_dependencies.
      final dev = _topLevelBlock(pubspec, 'dev_dependencies');
      expect(dev.containsKey('test'), isTrue);
    });
  });
}
