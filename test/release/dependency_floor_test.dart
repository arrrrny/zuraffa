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

/// Semver precedence for the 8.0.0[-dev.N] line used here.
/// Compares the numeric core (major.minor.patch), then the prerelease: a
/// prerelease sorts BELOW its release, and dev.N sorts by N — so
/// 8.0.0 > 8.0.0-dev.75 and 8.0.0-dev.75 > 8.0.0-dev.74.
int _cmp(String a, String b) {
  final pa = _core(a);
  final pb = _core(b);
  for (var i = 0; i < pa.length; i++) {
    if (pa[i] != pb[i]) return pa[i].compareTo(pb[i]);
  }
  final rap = _prerelease(a);
  final rbp = _prerelease(b);
  if (rap == null) return rbp == null ? 0 : 1; // release > prerelease
  if (rbp == null) return -1;
  return _cmpPrerelease(rap, rbp);
}

/// The numeric core `major.minor.patch` (leading dotted integers).
List<int> _core(String v) {
  final m = RegExp(r'^(\d+)\.(\d+)\.(\d+)').firstMatch(v)!;
  return [int.parse(m[1]!), int.parse(m[2]!), int.parse(m[3]!)];
}

/// The prerelease suffix after the first `-`, or null for a release.
String? _prerelease(String v) {
  final dash = v.indexOf('-');
  return dash < 0 ? null : v.substring(dash + 1);
}

int _cmpPrerelease(String a, String b) {
  final ia = a.split('.');
  final ib = b.split('.');
  final len = ia.length > ib.length ? ia.length : ib.length;
  for (var i = 0; i < len; i++) {
    if (i >= ia.length) return -1; // fewer identifiers = lower
    if (i >= ib.length) return 1;
    final x = ia[i];
    final y = ib[i];
    final nx = int.tryParse(x);
    final ny = int.tryParse(y);
    // Numeric identifiers sort below alphanumeric ones (semver §11).
    final cmp = nx != null && ny != null
        ? nx.compareTo(ny)
        : nx != null
        ? -1
        : ny != null
        ? 1
        : x.compareTo(y);
    if (cmp != 0) return cmp;
  }
  return 0;
}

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
