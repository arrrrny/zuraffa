// Regression guard for arrrrny/zuraffa#2722.
//
// The issue's acceptance IS the version floor: the facade and its self-host
// gate must resolve zuraffa_core at/after the fixed 8.0.0-dev.75 (dev.74 carries
// the ZfaModule.stop regression) and zuraffa_codegen at/after 8.0.0-dev.74 as a
// hosted release (dev.51 carried the 'Field' import collision; the dev.72 git
// ref this gate used to pin is on the pre-dev.74 line). The real boundary is
// the resolution recorded in the committed pubspec.lock files, so this test
// reads those — not a stubbed or hardcoded resolution.
import 'dart:io';

import 'package:test/test.dart';

/// Minimal semver-ish comparison for the 8.0.0-dev.N line used here.
/// Extracts the dotted integers and compares them component-wise; the
/// `-dev.N` suffix is captured as its trailing integer so dev.75 > dev.72.
int _cmp(String a, String b) {
  final na = _ints(a);
  final nb = _ints(b);
  final len = na.length > nb.length ? na.length : nb.length;
  for (var i = 0; i < len; i++) {
    final x = i < na.length ? na[i] : 0;
    final y = i < nb.length ? nb[i] : 0;
    if (x != y) return x.compareTo(y);
  }
  return 0;
}

List<int> _ints(String v) =>
    RegExp(r'\d+').allMatches(v).map((m) => int.parse(m[0]!)).toList();

/// Parses one package entry out of a Dart pubspec.lock (YAML) and returns its
/// resolved `version` and `source`. The lock format is machine-generated and
/// stable, so this reads the real resolution rather than a declared literal.
Map<String, String> _entry(String lock, String pkg) {
  final blocks = <String, String>{};
  String? cur;
  final buf = StringBuffer();
  for (final line in lock.split('\n')) {
    if (RegExp(r'^  \S').hasMatch(line) && !line.startsWith('    ')) {
      if (cur != null) blocks[cur] = buf.toString();
      cur = line.trim().replaceAll(RegExp(r':$'), '');
      buf.clear();
    } else {
      buf.writeln(line);
    }
  }
  if (cur != null) blocks[cur] = buf.toString();
  final b = blocks[pkg];
  if (b == null) return const {};
  return {
    'version': RegExp(r'version:\s*"([^"]+)"').firstMatch(b)?.group(1) ?? '',
    'source': RegExp(r'source:\s*(\S+)').firstMatch(b)?.group(1) ?? '',
  };
}

void main() {
  final rootLock = File('pubspec.lock').readAsStringSync();
  final gateLock = File('tool/zfa_self_host_gate/pubspec.lock')
      .readAsStringSync();

  group('#2722 version floor', () {
    test('root facade resolves zuraffa_core >= 8.0.0-dev.75', () {
      final e = _entry(rootLock, 'zuraffa_core');
      expect(
        e['version'],
        isNotEmpty,
        reason: 'root pubspec.lock must pin zuraffa_core',
      );
      expect(
        _cmp(e['version']!, '8.0.0-dev.75') >= 0,
        isTrue,
        reason:
            'root facade resolves zuraffa_core ${e['version']}; '
            'the floor must be at least the fixed 8.0.0-dev.75 '
            '(dev.74 carries the ZfaModule.stop regression)',
      );
    });

    test('self-host gate resolves zuraffa_core >= 8.0.0-dev.75', () {
      final e = _entry(gateLock, 'zuraffa_core');
      expect(
        e['version'],
        isNotEmpty,
        reason: 'gate pubspec.lock must pin zuraffa_core',
      );
      expect(
        _cmp(e['version']!, '8.0.0-dev.75') >= 0,
        isTrue,
        reason:
            'gate resolves zuraffa_core ${e['version']}; expected '
            '>= 8.0.0-dev.75',
      );
    });

    test('self-host gate uses zuraffa_codegen >= 8.0.0-dev.74 as a hosted '
        'release', () {
      final e = _entry(gateLock, 'zuraffa_codegen');
      expect(
        e['version'],
        isNotEmpty,
        reason: 'gate pubspec.lock must pin zuraffa_codegen',
      );
      expect(
        e['source'],
        'hosted',
        reason:
            'zuraffa_codegen must be a hosted release (>= 8.0.0-dev.74, '
            'collision-free); a git ref on the pre-dev.74 line reintroduces '
            'the #2654 Field collision risk',
      );
      expect(
        _cmp(e['version']!, '8.0.0-dev.74') >= 0,
        isTrue,
        reason:
            'gate resolves zuraffa_codegen ${e['version']}; expected '
            '>= 8.0.0-dev.74 (dev.51 had the Field import collision)',
      );
    });
  });
}
