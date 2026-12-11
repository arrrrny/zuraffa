// Issue #2406: a mutation scope that names a file or a test path that no
// longer exists sweeps nothing while still looking configured. This suite
// fails closed on both stale-manifest shapes: a `<file>` target missing from
// disk, and a `<command>` naming a missing test path. It also keeps the
// weights census honest: `mutation-weights.txt` must describe exactly the
// scope with a positive count per row, or the shard partition silently
// assigns a scoped file mass 0. The counts are a manual census (measured with
// a no-op sweep command); nothing else in the repo consumes the file yet.
import 'dart:io';

import 'package:test/test.dart';

final String _root = Directory.current.path;

String _read(String path) => File('$_root/$path').readAsStringSync();

bool _exists(String path) =>
    File('$_root/$path').existsSync() || Directory('$_root/$path').existsSync();

/// The `<file>` targets the manifest lists.
Set<String> scopeTargets(String xml) =>
    RegExp(r'<file>([^<]+)</file>')
        .allMatches(xml)
        .map((match) => match.group(1)!.trim())
        .toSet();

/// Every `<command>` body in the manifest.
List<String> commandTexts(String xml) =>
    RegExp(r'<command[^>]*>([^<]*)</command>')
        .allMatches(xml)
        .map((match) => match.group(1)!.trim())
        .toList();

/// True when a test-command token names a filesystem path: it carries a
/// separator, is the `test` directory itself, or ends in `.dart`.
bool _namesPath(String token) =>
    !token.startsWith('-') &&
    (token == 'test' || token.contains('/') || token.endsWith('.dart'));

/// The filesystem paths a manifest's test commands name.
Set<String> commandPaths(String xml) =>
    commandTexts(xml)
        .expand((line) => line.split(RegExp(r'\s+')))
        .where((token) => token.isNotEmpty && _namesPath(token))
        .toSet();

/// The `<path> <mutant count>` table, comments and blank lines skipped.
Map<String, int> weightsTable(String text) {
  final table = <String, int>{};
  for (final line in text.split('\n')) {
    final trimmed = line.trim();
    if (trimmed.isEmpty || trimmed.startsWith('#')) continue;
    final parts = trimmed.split(RegExp(r'\s+'));
    expect(parts, hasLength(2), reason: 'malformed weights row: $line');
    table[parts[0]] = int.parse(parts[1]);
  }
  return table;
}

void main() {
  final String scope = _read('mutation-scope.xml');
  final Set<String> targets = scopeTargets(scope);

  group('mutation-scope.xml names only things that exist', () {
    test('it lists at least one file', () {
      expect(targets, isNotEmpty, reason: 'the scope lists no files');
    });

    test('every scoped file exists', () {
      final missing = targets.where((path) => !_exists(path)).toList()..sort();
      expect(missing, isEmpty, reason: 'scope names missing files: $missing');
    });

    test('every test path its command names exists', () {
      final missing = commandPaths(
        scope,
      ).where((path) => !_exists(path)).toList()..sort();
      expect(
        missing,
        isEmpty,
        reason: 'the scope command names missing paths: $missing',
      );
    });
  });

  group('mutation-weights.txt describes exactly the scope', () {
    test('every scoped file has a row and every row names a scoped file', () {
      final table = weightsTable(_read('mutation-weights.txt'));
      final stale = table.keys.toSet().difference(targets);
      final unmeasured = targets.difference(table.keys.toSet());
      expect(
        stale,
        isEmpty,
        reason: 'rows naming files the scope no longer judges: $stale',
      );
      expect(
        unmeasured,
        isEmpty,
        reason: 'scoped files sweeping with mass 0: $unmeasured',
      );
    });

    test('every weight is a positive mutant count', () {
      final table = weightsTable(_read('mutation-weights.txt'));
      for (final entry in table.entries) {
        expect(
          entry.value,
          greaterThan(0),
          reason: '${entry.key} has a stale or zero count: ${entry.value}',
        );
      }
    });
  });
}
