// Regression guard for #2715: api.txt records the resolved dependency versions
// AND file paths, so a golden that is stale against the locked dependencies —
// e.g. after a caret resolution adopts a dev train that moved a symbol between
// files (zuraffa_core dev.75 moved ZfaWatch from zfa_type_registry.dart to
// zfa_watch.dart) — reds the api gate instead of being regenerated. This test
// asserts the golden records the locked zuraffa_core version, so a stale golden
// fails fast with the regeneration command. Reads the real pubspec.lock and
// api.txt; no hardcoded versions.
import 'dart:io';

import 'package:test/test.dart';

void main() {
  test('api.txt records the locked zuraffa_core version', () {
    final locked = _lockedVersion('pubspec.lock', 'zuraffa_core');
    expect(locked, isNotNull, reason: 'zuraffa_core not found in pubspec.lock');

    final golden = File('api.txt').readAsStringSync();
    final annotations = RegExp(
      r'^package:zuraffa_core/.*\((\^[^)]*)\):',
      multiLine: true,
    ).allMatches(golden).map((m) => m.group(1)!).toList();
    expect(
      annotations,
      isNotEmpty,
      reason: 'no zuraffa_core sections found in api.txt',
    );
    for (final annotation in annotations) {
      expect(
        annotation,
        '^$locked',
        reason:
            'api.txt is stale for zuraffa_core: locked $locked but the '
            'golden records $annotation — run `bash scripts/check_api.sh '
            '--write` and commit the regenerated golden',
      );
    }
  });
}

/// The `version:` inside the `  <name>:` block of a pubspec.lock entry.
String? _lockedVersion(String lockPath, String name) {
  final lines = File(lockPath).readAsStringSync().split('\n');
  for (var i = 0; i < lines.length; i++) {
    if (lines[i] == '  $name:') {
      for (var j = i + 1; j < lines.length; j++) {
        final line = lines[j];
        // Next top-level entry: a 0-space key (`sdks:`) or a 2-space key that
        // is not a deeper `    key:` field.
        if ((line.isNotEmpty && !line.startsWith(' ')) ||
            (line.startsWith('  ') && !line.startsWith('    '))) {
          break;
        }
        final version = RegExp(r'^    version: "([^"]+)"').firstMatch(line);
        if (version != null) return version.group(1)!;
      }
    }
  }
  return null;
}
